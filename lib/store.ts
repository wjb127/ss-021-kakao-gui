// SQLite 기반 저장소 (better-sqlite3, 동기 API를 async로 래핑)
import { getDb } from "./db";
import { existsSync } from "node:fs";
import { normalizeAttachmentMessage } from "./message-attachments";
import type {
  Analysis,
  CategoriesFile,
  Category,
  ClientRequest,
  ExternalChannel,
  ExternalMessage,
  ExternalThread,
  ExternalThreadStatus,
  Message,
  MessageCursor,
  MessagePage,
  RequestKind,
  RequestStatus,
  Urgency,
} from "./types";

interface CategoryRow {
  chat_id: string;
  category: Category;
}

interface AnalysisRow {
  chat_id: string;
  summary: string;
  urgency: string;
  todos: string;
  next_action: string;
  analyzed_at: string;
}

interface MessageRow {
  id: string;
  chat_id: string;
  sender_id: string;
  sender_name: string | null;
  text: string;
  is_from_me: number;
  timestamp: string;
  type: string;
  is_edited: number;
  is_deleted: number;
  deleted_at: string | null;
  local_file_path: string | null;
  attachment_json: string | null;
  reply_message_id: string | null;
  reply_sender_id: string | null;
  reply_sender_name: string | null;
  reply_text: string | null;
  reply_type: number | null;
}

// ─── categories ──────────────────────────────────────────────────────────────

export async function getCategories(): Promise<CategoriesFile> {
  const db = getDb();
  const rows = db.prepare("SELECT chat_id, category FROM categories").all() as CategoryRow[];
  return Object.fromEntries(rows.map((r) => [r.chat_id, r.category]));
}

export async function setCategory(
  chatId: string,
  category: Category | null,
): Promise<void> {
  const db = getDb();
  if (category === null) {
    db.prepare("DELETE FROM categories WHERE chat_id = ?").run(chatId);
  } else {
    db.prepare(
      "INSERT OR REPLACE INTO categories (chat_id, category) VALUES (?, ?)",
    ).run(chatId, category);
  }
}

// ─── analyses ────────────────────────────────────────────────────────────────

export async function getTodoForChat(chatId: string): Promise<Analysis | null> {
  const db = getDb();
  const row = db
    .prepare("SELECT * FROM analyses WHERE chat_id = ?")
    .get(chatId) as AnalysisRow | undefined;
  if (!row) return null;

  const urgency: Urgency =
    row.urgency === "Critical" ||
    row.urgency === "High" ||
    row.urgency === "Medium" ||
    row.urgency === "Low"
      ? (row.urgency as Urgency)
      : "Medium";

  return {
    summary: row.summary,
    urgency,
    todos: JSON.parse(row.todos) as string[],
    nextAction: row.next_action,
    analyzedAt: row.analyzed_at,
  };
}

export async function setTodoForChat(
  chatId: string,
  analysis: Analysis,
): Promise<void> {
  const db = getDb();
  db.prepare(
    `INSERT OR REPLACE INTO analyses
     (chat_id, summary, urgency, todos, next_action, analyzed_at)
     VALUES (?, ?, ?, ?, ?, ?)`,
  ).run(
    chatId,
    analysis.summary,
    analysis.urgency,
    JSON.stringify(analysis.todos),
    analysis.nextAction,
    analysis.analyzedAt,
  );
}

// ─── manual_chats ────────────────────────────────────────────────────────────

interface ManualChatRow {
  id: string;
  display_name: string;
  created_at: string;
  last_message_at: string;
}

export function getManualChats(): ManualChatRow[] {
  const db = getDb();
  return db.prepare("SELECT * FROM manual_chats ORDER BY last_message_at DESC").all() as ManualChatRow[];
}

export function createManualChat(displayName: string): string {
  const db = getDb();
  const now = new Date().toISOString();
  const id = `manual_${Date.now()}`;
  db.prepare(
    "INSERT INTO manual_chats (id, display_name, created_at, last_message_at) VALUES (?, ?, ?, ?)",
  ).run(id, displayName, now, now);
  return id;
}

export function deleteManualChat(id: string): void {
  const db = getDb();
  db.prepare("DELETE FROM manual_chats WHERE id = ?").run(id);
  db.prepare("DELETE FROM messages WHERE chat_id = ?").run(id);
}

/**
 * 문자 대화방(manual_sms_*)을 만들거나 갱신한다.
 * 이름은 연락처 이름(없으면 번호)으로 맞추고, 마지막 메시지 시각은 더 최근일 때만 올린다
 */
/** 문자 방을 열었을 때: 그 방의 마지막 메시지까지 읽음 */
export function markSmsRead(chatId: string): void {
  const db = getDb();
  const row = db
    .prepare("SELECT MAX(timestamp) AS t FROM messages WHERE chat_id = ?")
    .get(chatId) as { t: string | null };
  if (!row.t) return;
  db.prepare(
    `INSERT INTO sms_reads (chat_id, read_at) VALUES (?, ?)
     ON CONFLICT(chat_id) DO UPDATE SET read_at = MAX(sms_reads.read_at, excluded.read_at)`,
  ).run(chatId, row.t);
}

/** 문자 방별 안 읽은 받은 문자 수 */
export function getSmsUnreadCounts(): Map<string, number> {
  const db = getDb();
  const rows = db
    .prepare(
      `SELECT m.chat_id AS chat_id, COUNT(*) AS n FROM messages m
       LEFT JOIN sms_reads r ON r.chat_id = m.chat_id
       WHERE (m.chat_id LIKE 'manual_sms_%' OR m.chat_id LIKE 'manual_mail_%' OR m.chat_id LIKE 'manual_tg_%' OR m.chat_id LIKE 'manual_kmong_%') AND m.is_from_me = 0
         AND (r.read_at IS NULL OR m.timestamp > r.read_at)
       GROUP BY m.chat_id`,
    )
    .all() as Array<{ chat_id: string; n: number }>;
  return new Map(rows.map((r) => [r.chat_id, r.n]));
}

// ─── mail_meta (메일 제목·원문 HTML·답장 헤더) ────────────────────────────────

export interface MailMeta {
  message_id: string;
  chat_id: string;
  account: string;
  subject: string;
  from_addr: string;
  from_name: string;
  reply_to: string;
  rfc_message_id: string;
  refs: string;
  html: string | null;
  html_truncated: number;
}

export function upsertMailMeta(rows: MailMeta[]): void {
  if (rows.length === 0) return;
  const db = getDb();
  const stmt = db.prepare(
    `INSERT INTO mail_meta (message_id, chat_id, account, subject, from_addr, from_name, reply_to, rfc_message_id, refs, html, html_truncated)
     VALUES (@message_id, @chat_id, @account, @subject, @from_addr, @from_name, @reply_to, @rfc_message_id, @refs, @html, @html_truncated)
     ON CONFLICT(message_id) DO UPDATE SET
       subject = excluded.subject, from_addr = excluded.from_addr, from_name = excluded.from_name,
       reply_to = excluded.reply_to, rfc_message_id = excluded.rfc_message_id, refs = excluded.refs,
       html = excluded.html, html_truncated = excluded.html_truncated`,
  );
  db.transaction((items: MailMeta[]) => {
    for (const r of items) stmt.run(r);
  })(rows);
}

/** 방의 메일 정보 목록 (HTML 본문은 빼고 있는지만) */
export function getMailMetaForChat(
  chatId: string,
): Array<Omit<MailMeta, "html"> & { has_html: number }> {
  return getDb()
    .prepare(
      `SELECT message_id, chat_id, account, subject, from_addr, from_name, reply_to, rfc_message_id, refs,
              html_truncated, (html IS NOT NULL AND html <> '') AS has_html
         FROM mail_meta WHERE chat_id = ?`,
    )
    .all(chatId) as Array<Omit<MailMeta, "html"> & { has_html: number }>;
}

export function getMailMeta(messageId: string): MailMeta | null {
  return (
    (getDb().prepare("SELECT * FROM mail_meta WHERE message_id = ?").get(messageId) as MailMeta | undefined) ?? null
  );
}

/** ID 가 패턴(LIKE)에 맞는 메시지 ID 들 */
export function getDbMessageIdsLike(pattern: string): string[] {
  return (getDb().prepare("SELECT id FROM messages WHERE id LIKE ?").all(pattern) as Array<{ id: string }>).map((r) => r.id);
}

/** 메일 방이 목록에 있는지 */
export function mailRoomExists(chatId: string): boolean {
  return !!getDb().prepare("SELECT 1 FROM manual_chats WHERE id = ?").get(chatId);
}

/** 앱에서 보낸 답장 임시 기록(mailsent_*)을 보낸편지함에서 가져온 것으로 바꾸기 전에 지운다 */
export function replaceLocalSentByRfc(rfcMessageId: string): void {
  const db = getDb();
  const rows = db
    .prepare("SELECT message_id FROM mail_meta WHERE rfc_message_id = ? AND message_id LIKE 'mailsent_%'")
    .all(rfcMessageId) as Array<{ message_id: string }>;
  for (const r of rows) {
    db.prepare("DELETE FROM messages WHERE id = ?").run(r.message_id);
    db.prepare("DELETE FROM mail_meta WHERE message_id = ?").run(r.message_id);
  }
}

/** 이미 저장된 메시지 ID 들 */
export function existingMessageIds(ids: string[]): Set<string> {
  if (ids.length === 0) return new Set();
  const db = getDb();
  const out = new Set<string>();
  const stmt = db.prepare("SELECT id FROM messages WHERE id = ?");
  for (const id of ids) if (stmt.get(id)) out.add(id);
  return out;
}

/** 방의 읽은 시각을 이 시각까지 올린다 (더 최근에 읽은 기록은 그대로) */
export function markSmsReadUntil(chatId: string, until: string): void {
  getDb()
    .prepare(
      `INSERT INTO sms_reads (chat_id, read_at) VALUES (?, ?)
       ON CONFLICT(chat_id) DO UPDATE SET read_at = MAX(sms_reads.read_at, excluded.read_at)`,
    )
    .run(chatId, until);
}

/** 분류가 아직 없는 방만 고객(client)으로 둔다 (사람이 정한 분류는 건드리지 않는다) */
export function setCategoryIfMissing(chatId: string, category: Category): void {
  getDb().prepare("INSERT OR IGNORE INTO categories (chat_id, category) VALUES (?, ?)").run(chatId, category);
}

/** 크몽 방 전체 중 분류가 없는 방을 고객으로 (처음 한 번만. 바꾼 건 수를 돌려준다) */
export function defaultKmongRoomsToClient(): number {
  return getDb()
    .prepare(
      `INSERT OR IGNORE INTO categories (chat_id, category)
       SELECT id, 'client' FROM manual_chats WHERE id LIKE 'manual\\_kmong\\_%' ESCAPE '\\'`,
    )
    .run().changes;
}

/** 이 수동 대화방(manual_*)이 이미 있나 */
export function hasManualChat(id: string): boolean {
  return !!getDb().prepare("SELECT 1 FROM manual_chats WHERE id = ?").get(id);
}

/** 문자·텔레그램처럼 수집기가 채우는 대화방을 만들거나 갱신한다 (이름은 비어 있지 않을 때만, 마지막 시각은 더 최근일 때만) */
export function upsertSmsChat(id: string, displayName: string, lastMessageAt: string): void {
  const db = getDb();
  db.prepare(
    `INSERT INTO manual_chats (id, display_name, created_at, last_message_at) VALUES (?, ?, ?, ?)
     ON CONFLICT(id) DO UPDATE SET
       display_name = CASE WHEN excluded.display_name <> '' THEN excluded.display_name ELSE manual_chats.display_name END,
       last_message_at = MAX(manual_chats.last_message_at, excluded.last_message_at)`,
  ).run(id, displayName, new Date().toISOString(), lastMessageAt);
}

export function updateManualChatLastMessage(id: string, timestamp: string): void {
  const db = getDb();
  db.prepare("UPDATE manual_chats SET last_message_at = ? WHERE id = ?").run(timestamp, id);
}

// ─── memos ───────────────────────────────────────────────────────────────────

export function getMemo(chatId: string): string {
  const db = getDb();
  const row = db
    .prepare("SELECT content FROM memos WHERE chat_id = ?")
    .get(chatId) as { content: string } | undefined;
  return row?.content ?? "";
}

export function setMemo(chatId: string, content: string): void {
  const db = getDb();
  db.prepare(
    `INSERT OR REPLACE INTO memos (chat_id, content, updated_at)
     VALUES (?, ?, ?)`,
  ).run(chatId, content, new Date().toISOString());
}

// ─── project_paths ───────────────────────────────────────────────────────────

export function getProjectPaths(chatId: string): string[] {
  const db = getDb();
  const rows = db
    .prepare(
      "SELECT project_path FROM project_paths WHERE chat_id = ? ORDER BY sort_order IS NULL, sort_order ASC, id ASC",
    )
    .all(chatId) as { project_path: string }[];
  return rows.map((r) => r.project_path);
}

export function addProjectPath(chatId: string, projectPath: string): void {
  const db = getDb();
  db.prepare(
    "INSERT OR IGNORE INTO project_paths (chat_id, project_path) VALUES (?, ?)",
  ).run(chatId, projectPath.trim());
}

/** 연결 프로젝트 순서 바꾸기. paths 는 지금 연결된 경로 전부를 원하는 순서로 (첫 번째가 1순위) */
export function setProjectPathOrder(chatId: string, paths: string[]): boolean {
  const db = getDb();
  const current = getProjectPaths(chatId);
  if (paths.length !== current.length || new Set(paths).size !== paths.length) return false;
  if (!paths.every((p) => current.includes(p))) return false;
  const update = db.prepare(
    "UPDATE project_paths SET sort_order = ? WHERE chat_id = ? AND project_path = ?",
  );
  db.transaction(() => {
    paths.forEach((p, i) => update.run(i, chatId, p));
  })();
  return true;
}

export function removeProjectPath(chatId: string, projectPath: string): void {
  const db = getDb();
  db.prepare(
    "DELETE FROM project_paths WHERE chat_id = ? AND project_path = ?",
  ).run(chatId, projectPath);
}

// 하위 호환 — 단일 경로 조회 (save-context에서 사용)
export function getProjectPath(chatId: string): string | null {
  const paths = getProjectPaths(chatId);
  return paths[0] ?? null;
}

// ─── last_seen (폴링 워커용) ─────────────────────────────────────────────────

export function getLastSeen(chatId: string): string | null {
  const db = getDb();
  const row = db
    .prepare("SELECT timestamp FROM last_seen WHERE chat_id = ?")
    .get(chatId) as { timestamp: string } | undefined;
  return row?.timestamp ?? null;
}

export function setLastSeen(chatId: string, timestamp: string): void {
  const db = getDb();
  db.prepare(
    "INSERT OR REPLACE INTO last_seen (chat_id, timestamp) VALUES (?, ?)",
  ).run(chatId, timestamp);
}

export function getAllLastSeen(): Record<string, string> {
  const db = getDb();
  const rows = db
    .prepare("SELECT chat_id, timestamp FROM last_seen")
    .all() as { chat_id: string; timestamp: string }[];
  return Object.fromEntries(rows.map((r) => [r.chat_id, r.timestamp]));
}

// ─── app_settings (key-value) ────────────────────────────────────────────────

export function getSetting(key: string): string | null {
  const db = getDb();
  const row = db
    .prepare("SELECT value FROM app_settings WHERE key = ?")
    .get(key) as { value: string } | undefined;
  return row?.value ?? null;
}

export function setSetting(key: string, value: string): void {
  const db = getDb();
  db.prepare(
    `INSERT INTO app_settings (key, value) VALUES (?, ?)
     ON CONFLICT(key) DO UPDATE SET value = excluded.value
     WHERE app_settings.value IS NOT excluded.value`,
  ).run(key, value);
}

// ─── claude_runs ─────────────────────────────────────────────────────────────

export type RunStatus = "running" | "success" | "error" | "cancelled";

export interface ClaudeRun {
  id: string;
  chat_id: string;
  project_path: string;
  prompt: string;
  output: string;
  status: RunStatus;
  exit_code: number | null;
  started_at: string;
  finished_at: string | null;
}

interface ClaudeRunRow {
  id: string;
  chat_id: string;
  project_path: string;
  prompt: string;
  output: string;
  status: string;
  exit_code: number | null;
  started_at: string;
  finished_at: string | null;
}

function rowToRun(r: ClaudeRunRow): ClaudeRun {
  const status: RunStatus =
    r.status === "running" || r.status === "success" || r.status === "error"
      ? (r.status as RunStatus)
      : "error";
  return { ...r, status };
}

export function createClaudeRun(
  chatId: string,
  projectPath: string,
  prompt: string,
): string {
  const db = getDb();
  const id = `run_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`;
  db.prepare(
    `INSERT INTO claude_runs (id, chat_id, project_path, prompt, status, started_at)
     VALUES (?, ?, ?, ?, 'running', ?)`,
  ).run(id, chatId, projectPath, prompt, new Date().toISOString());
  return id;
}

export function appendClaudeRunOutput(id: string, chunk: string): void {
  const db = getDb();
  db.prepare(
    "UPDATE claude_runs SET output = output || ? WHERE id = ?",
  ).run(chunk, id);
}

export function finishClaudeRun(
  id: string,
  status: RunStatus,
  exitCode: number | null,
): void {
  const db = getDb();
  db.prepare(
    "UPDATE claude_runs SET status = ?, exit_code = ?, finished_at = ? WHERE id = ?",
  ).run(status, exitCode, new Date().toISOString(), id);
}

// 서버 부팅 시 호출 — 'running'으로 남은 run은 전부 orphan이다.
// 자식 프로세스 레지스트리가 globalThis에 있어 프로세스가 죽으면
// finishClaudeRun을 호출할 주체가 사라지기 때문에 영원히 running으로 남는다.
export function reapOrphanRuns(): number {
  const db = getDb();
  const res = db
    .prepare(
      `UPDATE claude_runs
       SET status = 'error',
           finished_at = ?,
           output = output || ?
       WHERE status = 'running'`,
    )
    .run(
      new Date().toISOString(),
      "\n[orphan] 서버가 재시작되어 실행 결과를 확인할 수 없음 — error 처리\n",
    );
  return res.changes;
}

export function getClaudeRun(id: string): ClaudeRun | null {
  const db = getDb();
  const row = db
    .prepare("SELECT * FROM claude_runs WHERE id = ?")
    .get(id) as ClaudeRunRow | undefined;
  return row ? rowToRun(row) : null;
}

export function listClaudeRunsByChat(chatId: string, limit = 20): ClaudeRun[] {
  const db = getDb();
  const rows = db
    .prepare(
      "SELECT * FROM claude_runs WHERE chat_id = ? ORDER BY started_at DESC LIMIT ?",
    )
    .all(chatId, limit) as ClaudeRunRow[];
  return rows.map(rowToRun);
}

// ─── messages (캐시) ─────────────────────────────────────────────────────────

function rowToMessage(row: MessageRow): Message {
  let attachment: Message["attachment"];
  if (row.attachment_json) {
    try {
      attachment = JSON.parse(row.attachment_json) as Message["attachment"];
    } catch {
      attachment = undefined;
    }
  }
  return {
    id: row.id,
    chat_id: row.chat_id,
    sender_id: row.sender_id,
    sender_name: row.sender_name ?? undefined,
    text: row.text,
    is_from_me: row.is_from_me === 1,
    timestamp: row.timestamp,
    type: row.type,
    is_edited: row.is_edited === 1,
    is_deleted: row.is_deleted === 1,
    deleted_at: row.deleted_at ?? undefined,
    localFilePath: row.local_file_path ?? undefined,
    attachment,
    reply: row.reply_message_id
      ? {
          messageId: row.reply_message_id,
          senderId: row.reply_sender_id ?? "",
          senderName: row.reply_sender_name ?? undefined,
          text: row.reply_text ?? "",
          type: row.reply_type ?? 1,
        }
      : undefined,
  };
}

export function getCachedMessages(chatId: string, since?: string): Message[] {
  const db = getDb();
  const rows = (since
    ? db.prepare("SELECT * FROM messages WHERE chat_id = ? AND julianday(timestamp) >= julianday(?) ORDER BY timestamp ASC, id ASC")
      .all(chatId, since)
    : db.prepare("SELECT * FROM messages WHERE chat_id = ? ORDER BY timestamp ASC, id ASC")
      .all(chatId)) as MessageRow[];
  return resolveDownloadPaths(chatId, rows.map(rowToMessage));
}

export function resolveDownloadPaths(chatId: string, messages: Message[]): Message[] {
  const downloads = new Map(getDownloadsForChat(chatId).map((item) => [item.messageId, item.filePath]));
  return messages.map((message) => {
    const downloaded = downloads.get(message.id);
    const localFilePath = downloaded && existsSync(downloaded) ? downloaded
      : message.localFilePath && existsSync(message.localFilePath) ? message.localFilePath : undefined;
    return normalizeAttachmentMessage({ ...message, localFilePath });
  });
}

export function getCachedMessageCount(chatId: string): number {
  const db = getDb();
  const row = db
    .prepare("SELECT COUNT(*) AS count FROM messages WHERE chat_id = ?")
    .get(chatId) as { count: number };
  return row.count;
}

export function getCachedMessagePage(
  chatId: string,
  options?: { before?: MessageCursor | null; limit?: number },
): MessagePage {
  const db = getDb();
  const limit = Math.max(50, Math.min(options?.limit ?? 300, 500));
  const before = options?.before;
  const rows = before
    ? db.prepare(
        `SELECT * FROM messages
         WHERE chat_id = ?
           AND (timestamp < ? OR (timestamp = ? AND id < ?))
         ORDER BY timestamp DESC, id DESC
         LIMIT ?`,
      ).all(
        chatId,
        before.timestamp,
        before.timestamp,
        before.id,
        limit + 1,
      ) as MessageRow[]
    : db.prepare(
        `SELECT * FROM messages
         WHERE chat_id = ?
         ORDER BY timestamp DESC, id DESC
         LIMIT ?`,
      ).all(chatId, limit + 1) as MessageRow[];
  const hasMore = rows.length > limit;
  const pageRows = rows.slice(0, limit).reverse();
  const first = pageRows[0];

  return {
    messages: resolveDownloadPaths(chatId, pageRows.map(rowToMessage)),
    hasMore,
    nextCursor:
      hasMore && first
        ? { timestamp: first.timestamp, id: first.id }
        : null,
    total: getCachedMessageCount(chatId),
  };
}

// 검색 결과로 이동할 때 대상 메시지 전후 맥락을 함께 반환한다.
export function getCachedMessageContext(
  chatId: string,
  messageId: string,
  radius = 60,
): Message[] {
  const db = getDb();
  const contextRadius = Math.max(20, Math.min(radius, 150));
  const target = db
    .prepare("SELECT * FROM messages WHERE chat_id = ? AND id = ?")
    .get(chatId, messageId) as MessageRow | undefined;
  if (!target) return [];

  const before = db.prepare(
    `SELECT * FROM messages
     WHERE chat_id = ?
       AND (timestamp < ? OR (timestamp = ? AND id < ?))
     ORDER BY timestamp DESC, id DESC
     LIMIT ?`,
  ).all(
    chatId,
    target.timestamp,
    target.timestamp,
    target.id,
    contextRadius,
  ) as MessageRow[];
  const after = db.prepare(
    `SELECT * FROM messages
     WHERE chat_id = ?
       AND (timestamp > ? OR (timestamp = ? AND id > ?))
     ORDER BY timestamp ASC, id ASC
     LIMIT ?`,
  ).all(
    chatId,
    target.timestamp,
    target.timestamp,
    target.id,
    contextRadius,
  ) as MessageRow[];

  return resolveDownloadPaths(chatId, [
    ...before.reverse(),
    target,
    ...after,
  ].map(rowToMessage));
}

// 특정 채팅의 모든 메시지 삭제 (새로파싱 모드용)
export function deleteMessagesForChat(chatId: string): void {
  const db = getDb();
  db.prepare("DELETE FROM messages WHERE chat_id = ?").run(chatId);
}

// ─── downloads (인박스 자체 다운로드 추적) ───────────────────────────────────

export interface DownloadRecord {
  messageId: string;
  chatId: string;
  filePath: string;
  url: string;
  size: number | null;
  downloadedAt: string;
}

interface DownloadRow {
  message_id: string;
  chat_id: string;
  file_path: string;
  url: string;
  size: number | null;
  downloaded_at: string;
}

function rowToDownload(r: DownloadRow): DownloadRecord {
  return {
    messageId: r.message_id,
    chatId: r.chat_id,
    filePath: r.file_path,
    url: r.url,
    size: r.size,
    downloadedAt: r.downloaded_at,
  };
}

export function recordDownload(rec: Omit<DownloadRecord, "downloadedAt">): void {
  const db = getDb();
  db.transaction(() => {
    db.prepare(
      `INSERT OR REPLACE INTO downloads
       (message_id, chat_id, file_path, url, size, downloaded_at)
       VALUES (?, ?, ?, ?, ?, ?)`,
    ).run(
      rec.messageId,
      rec.chatId,
      rec.filePath,
      rec.url,
      rec.size,
      new Date().toISOString(),
    );
    db.prepare("UPDATE messages SET local_file_path = ? WHERE id = ? AND chat_id = ?")
      .run(rec.filePath, rec.messageId, rec.chatId);
  }).immediate();
}

export function getDownload(messageId: string): DownloadRecord | null {
  const db = getDb();
  const row = db
    .prepare("SELECT * FROM downloads WHERE message_id = ?")
    .get(messageId) as DownloadRow | undefined;
  return row ? rowToDownload(row) : null;
}

export function getDownloadsForChat(chatId: string): DownloadRecord[] {
  const db = getDb();
  const rows = db
    .prepare("SELECT * FROM downloads WHERE chat_id = ?")
    .all(chatId) as DownloadRow[];
  return rows.map(rowToDownload);
}

// ─── messages (캐시 헬퍼) ────────────────────────────────────────────────────

// 삭제 이벤트는 tombstone으로만 기록하고 원문과 첨부 데이터는 유지한다.
export function upsertMessages(messages: Message[]): void {
  if (messages.length === 0) return;
  const db = getDb();
  const insert = db.prepare(
    `INSERT INTO messages
     (id, chat_id, sender_id, text, is_from_me, timestamp, type, is_edited,
      is_deleted, deleted_at, sender_name, local_file_path, attachment_json,
      reply_message_id, reply_sender_id, reply_sender_name, reply_text, reply_type)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(id) DO UPDATE SET
       chat_id = excluded.chat_id,
       sender_id = excluded.sender_id,
       text = excluded.text,
       is_from_me = excluded.is_from_me,
       timestamp = excluded.timestamp,
       type = excluded.type,
       is_edited = excluded.is_edited,
       is_deleted = CASE
         WHEN messages.is_deleted = 1 OR excluded.is_deleted = 1 THEN 1
         ELSE 0
       END,
       deleted_at = COALESCE(messages.deleted_at, excluded.deleted_at),
       sender_name = COALESCE(excluded.sender_name, messages.sender_name),
       local_file_path = COALESCE(excluded.local_file_path, messages.local_file_path),
       attachment_json = COALESCE(excluded.attachment_json, messages.attachment_json),
       reply_message_id = excluded.reply_message_id,
       reply_sender_id = excluded.reply_sender_id,
       reply_sender_name = excluded.reply_sender_name,
       reply_text = excluded.reply_text,
       reply_type = excluded.reply_type`,
  );
  const markDeleted = db.prepare(
    `UPDATE messages
     SET is_deleted = 1, deleted_at = COALESCE(deleted_at, ?)
     WHERE id = ?`,
  );
  const insertMany = db.transaction((msgs: Message[]) => {
    for (const m of msgs) {
      // 카톡 '보내는 중' 임시 행(int64 최댓값 번호)은 캐시하지 않는다 — 진짜 메시지로 대체되지 않고 남아 유령이 된다
      if (m.id === "9223372036854775807") continue;
      insert.run(
        m.id,
        m.chat_id,
        m.sender_id,
        m.text,
        m.is_from_me ? 1 : 0,
        m.timestamp,
        m.type,
        m.is_edited ? 1 : 0,
        m.is_deleted ? 1 : 0,
        m.deleted_at ?? null,
        m.sender_name ?? null,
        m.localFilePath ?? null,
        m.attachment ? JSON.stringify(m.attachment) : null,
        m.reply?.messageId ?? null,
        m.reply?.senderId ?? null,
        m.reply?.senderName ?? null,
        m.reply?.text ?? null,
        m.reply?.type ?? null,
      );
    }
    for (const event of msgs) {
      if (event.deleted_message_id) {
        markDeleted.run(event.timestamp, event.deleted_message_id);
      }
    }
  });
  insertMany(messages);
}

export function replaceCachedMessage(
  temporaryId: string,
  message: Message,
): void {
  upsertMessages([message]);
  if (temporaryId !== message.id) {
    getDb().prepare("DELETE FROM messages WHERE id = ?").run(temporaryId);
  }
}

// ─── requests (고객 요청 자동 추출) ──────────────────────────────────────────

interface RequestRow {
  id: string;
  chat_id: string;
  source_msg_id: string | null;
  title: string;
  detail: string;
  kind: string;
  status: string;
  project_path: string | null;
  confidence: number | null;
  run_id: string | null;
  created_at: string;
  updated_at: string;
}

const REQUEST_KINDS: RequestKind[] = [
  "fix",
  "feature",
  "asset",
  "question",
  "payment",
  "info",
];
const REQUEST_STATUSES: RequestStatus[] = [
  "open",
  "in_progress",
  "done",
  "dismissed",
];

function rowToRequest(r: RequestRow): ClientRequest {
  return {
    id: r.id,
    chatId: r.chat_id,
    sourceMsgId: r.source_msg_id,
    title: r.title,
    detail: r.detail,
    kind: REQUEST_KINDS.includes(r.kind as RequestKind)
      ? (r.kind as RequestKind)
      : "info",
    status: REQUEST_STATUSES.includes(r.status as RequestStatus)
      ? (r.status as RequestStatus)
      : "open",
    projectPath: r.project_path,
    confidence: r.confidence,
    runId: r.run_id,
    createdAt: r.created_at,
    updatedAt: r.updated_at,
  };
}

export interface NewRequest {
  chatId: string;
  sourceMsgId?: string | null;
  title: string;
  detail?: string;
  kind: RequestKind;
  confidence?: number | null;
}

// 새 요청 일괄 저장. 반환값은 실제 삽입 건수
export function insertRequests(reqs: NewRequest[]): number {
  if (reqs.length === 0) return 0;
  const db = getDb();
  const now = new Date().toISOString();
  const stmt = db.prepare(
    `INSERT INTO requests
     (id, chat_id, source_msg_id, title, detail, kind, status, confidence, created_at, updated_at)
     VALUES (?, ?, ?, ?, ?, ?, 'open', ?, ?, ?)`,
  );
  let inserted = 0;
  const run = db.transaction((items: NewRequest[]) => {
    for (const r of items) {
      const id = `req_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`;
      stmt.run(
        id,
        r.chatId,
        r.sourceMsgId ?? null,
        r.title,
        r.detail ?? "",
        r.kind,
        r.confidence ?? null,
        now,
        now,
      );
      inserted++;
    }
  });
  run(reqs);
  return inserted;
}

export function getOpenRequests(chatId: string): ClientRequest[] {
  const db = getDb();
  const rows = db
    .prepare(
      "SELECT * FROM requests WHERE chat_id = ? AND status = 'open' ORDER BY created_at ASC",
    )
    .all(chatId) as RequestRow[];
  return rows.map(rowToRequest);
}

export function listRequests(opts?: {
  status?: RequestStatus;
  chatId?: string;
  limit?: number;
  allowedChatIds?: string[];
}): ClientRequest[] {
  const db = getDb();
  const where: string[] = [];
  const params: (string | number)[] = [];
  if (opts?.status) {
    where.push("status = ?");
    params.push(opts.status);
  }
  if (opts?.chatId) {
    where.push("chat_id = ?");
    params.push(opts.chatId);
  }
  if (opts?.allowedChatIds) {
    where.push("chat_id IN (SELECT value FROM json_each(?))");
    params.push(JSON.stringify(opts.allowedChatIds));
  }
  const sql =
    "SELECT * FROM requests" +
    (where.length ? ` WHERE ${where.join(" AND ")}` : "") +
    " ORDER BY created_at DESC LIMIT ?";
  params.push(opts?.limit ?? 300);
  const rows = db.prepare(sql).all(...params) as RequestRow[];
  return rows.map(rowToRequest);
}

export function updateRequestStatus(id: string, status: RequestStatus): boolean {
  const db = getDb();
  const res = db
    .prepare("UPDATE requests SET status = ?, updated_at = ? WHERE id = ?")
    .run(status, new Date().toISOString(), id);
  return res.changes > 0;
}

export function setRequestProjectPath(id: string, projectPath: string): void {
  const db = getDb();
  db.prepare(
    "UPDATE requests SET project_path = ?, updated_at = ? WHERE id = ?",
  ).run(projectPath, new Date().toISOString(), id);
}

// ─── extract_state (요청 추출 커서) ──────────────────────────────────────────

export interface ExtractState {
  lastMsgTs: string | null;
  lastExtractedAt: string;
}

export function getExtractState(chatId: string): ExtractState | null {
  const db = getDb();
  const row = db
    .prepare(
      "SELECT last_msg_ts, last_extracted_at FROM extract_state WHERE chat_id = ?",
    )
    .get(chatId) as
    | { last_msg_ts: string | null; last_extracted_at: string }
    | undefined;
  if (!row) return null;
  return { lastMsgTs: row.last_msg_ts, lastExtractedAt: row.last_extracted_at };
}

export function setExtractState(chatId: string, lastMsgTs: string): void {
  const db = getDb();
  db.prepare(
    `INSERT OR REPLACE INTO extract_state (chat_id, last_msg_ts, last_extracted_at)
     VALUES (?, ?, ?)`,
  ).run(chatId, lastMsgTs, new Date().toISOString());
}

// ─── 일일 사용 카운터 (API 호출 상한용) ──────────────────────────────────────

function todayKey(prefix: string): string {
  const d = new Date();
  const day = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
  return `${prefix}:${day}`;
}

export function getDailyCount(prefix: string): number {
  const raw = getSetting(todayKey(prefix));
  const n = raw ? parseInt(raw, 10) : 0;
  return Number.isFinite(n) ? n : 0;
}

export function incrementDailyCount(prefix: string): number {
  const next = getDailyCount(prefix) + 1;
  setSetting(todayKey(prefix), String(next));
  return next;
}

function formatPreviewText(text: string, type: string): string {
  // 원문에 반쪽 이모지가 있어도 JSON 을 엄격히 읽는 데스크 앱이 목록 전체를 버리지 않게 정리한다.
  const cleaned = text.toWellFormed().replace(/\s+/g, " ").trim();
  if (cleaned) {
    // UTF-16 단위로 자르면 이모지가 반쪽이 나므로 글자(코드 포인트) 단위로 자른다.
    const chars = Array.from(cleaned);
    return chars.length > 80 ? `${chars.slice(0, 79).join("")}…` : cleaned;
  }
  if (type === "photo" || type === "image" || type === "multi_photo") return "[사진]";
  if (type === "video") return "[동영상]";
  if (type === "file") return "[파일]";
  if (type === "audio") return "[음성]";
  return "[메시지]";
}

export function getLastMessagePreviews(): Map<string, string> {
  const db = getDb();
  const rows = db
    .prepare(
      `SELECT chat_id, text, type
       FROM (
         SELECT chat_id, text, type,
                ROW_NUMBER() OVER (PARTITION BY chat_id ORDER BY timestamp DESC, id DESC) AS rn
         FROM messages
         WHERE is_deleted = 0
       )
       WHERE rn = 1`,
    )
    .all() as { chat_id: string; text: string; type: string }[];
  const result = new Map<string, string>();
  for (const row of rows) {
    result.set(row.chat_id, formatPreviewText(row.text ?? "", row.type ?? "text"));
  }
  return result;
}

// ─── 외부 알림 (크몽·숨고·카톡 알림 묶음) ─────────────────────────────────────

interface ExternalThreadRow {
  id: number;
  thread_key: string;
  channel: ExternalChannel;
  chat_id: string | null;
  title: string;
  actionable: number;
  status: ExternalThreadStatus;
  first_at: string;
  last_at: string;
  done_at: string | null;
  notified: number;
  message_count: number;
  preview: string | null;
}

interface ExternalMessageRow {
  id: number;
  thread_id: number;
  rec_id: number;
  body: string;
  at: string;
}

const EXTERNAL_THREAD_SELECT = `
  SELECT t.*,
         (SELECT COUNT(*) FROM external_messages m WHERE m.thread_id = t.id) AS message_count,
         (SELECT m.body FROM external_messages m WHERE m.thread_id = t.id
          ORDER BY m.at DESC, m.id DESC LIMIT 1) AS preview
  FROM external_threads t`;

function rowToExternalThread(row: ExternalThreadRow): ExternalThread {
  return {
    id: row.id,
    threadKey: row.thread_key,
    channel: row.channel,
    chatId: row.chat_id,
    title: row.title,
    actionable: row.actionable === 1,
    status: row.status,
    firstAt: row.first_at,
    lastAt: row.last_at,
    doneAt: row.done_at,
    notified: row.notified === 1,
    messageCount: row.message_count,
    preview: row.preview ?? "",
  };
}

function rowToExternalMessage(row: ExternalMessageRow): ExternalMessage {
  return {
    id: row.id,
    threadId: row.thread_id,
    recId: row.rec_id,
    body: row.body,
    at: row.at,
  };
}

/**
 * 이미 저장한 알림인지 (rec_id + 받은 시각 기준).
 * rec_id 만 보면 알림 DB 초기화 뒤 번호가 겹친 새 알림을 버린다.
 */
export function hasExternalMessage(recId: number, at: string): boolean {
  return Boolean(
    getDb()
      .prepare("SELECT 1 FROM external_messages WHERE rec_id = ? AND at = ?")
      .get(recId, at),
  );
}

/**
 * 이어 붙일 열린 묶음을 찾는다.
 * sinceAt 을 주면 last_at 이 그 시각 이후인 묶음만 본다 (크몽·숨고 연속 알림 묶기용).
 * actionable 을 주면 같은 판정의 묶음만 본다 (광고와 일반 메시지를 섞지 않음).
 */
export function findOpenExternalThread(
  threadKey: string,
  opts?: { sinceAt?: string; actionable?: boolean },
): ExternalThread | null {
  const where = ["t.thread_key = ?", "t.status = 'open'"];
  const params: Array<string | number> = [threadKey];
  if (opts?.sinceAt) {
    where.push("t.last_at >= ?");
    params.push(opts.sinceAt);
  }
  if (opts?.actionable !== undefined) {
    where.push("t.actionable = ?");
    params.push(opts.actionable ? 1 : 0);
  }
  const row = getDb()
    .prepare(`${EXTERNAL_THREAD_SELECT} WHERE ${where.join(" AND ")} ORDER BY t.id DESC LIMIT 1`)
    .get(...params) as ExternalThreadRow | undefined;
  return row ? rowToExternalThread(row) : null;
}

export function createExternalThread(input: {
  threadKey: string;
  channel: ExternalChannel;
  chatId: string | null;
  title: string;
  actionable: boolean;
  at: string;
}): number {
  const result = getDb()
    .prepare(
      `INSERT INTO external_threads
         (thread_key, channel, chat_id, title, actionable, status, first_at, last_at)
       VALUES (?, ?, ?, ?, ?, 'open', ?, ?)`,
    )
    .run(
      input.threadKey,
      input.channel,
      input.chatId,
      input.title,
      input.actionable ? 1 : 0,
      input.at,
      input.at,
    );
  return Number(result.lastInsertRowid);
}

/**
 * 묶음에 메시지 한 건을 넣고 last_at 을 늦은 쪽으로 갱신한다.
 * 같은 (rec_id, at) 가 이미 있으면 넣지 않고 false 를 돌려준다.
 */
export function appendExternalMessage(input: {
  threadId: number;
  recId: number;
  body: string;
  at: string;
}): boolean {
  const db = getDb();
  const run = db.transaction(() => {
    const inserted = db
      .prepare(
        "INSERT OR IGNORE INTO external_messages (thread_id, rec_id, body, at) VALUES (?, ?, ?, ?)",
      )
      .run(input.threadId, input.recId, input.body, input.at);
    if (inserted.changes === 0) return false;
    db.prepare(
      "UPDATE external_threads SET last_at = MAX(last_at, ?) WHERE id = ?",
    ).run(input.at, input.threadId);
    return true;
  });
  return run();
}

export function getExternalThread(id: number): ExternalThread | null {
  const row = getDb()
    .prepare(`${EXTERNAL_THREAD_SELECT} WHERE t.id = ?`)
    .get(id) as ExternalThreadRow | undefined;
  return row ? rowToExternalThread(row) : null;
}

export function listExternalThreads(opts?: {
  status?: ExternalThreadStatus;
  channels?: ExternalChannel[];
  limit?: number;
}): ExternalThread[] {
  const where: string[] = [];
  const params: Array<string | number> = [];
  if (opts?.status) {
    where.push("t.status = ?");
    params.push(opts.status);
  }
  if (opts?.channels && opts.channels.length > 0) {
    where.push(`t.channel IN (${opts.channels.map(() => "?").join(",")})`);
    params.push(...opts.channels);
  }
  const limit = Math.max(1, Math.min(500, opts?.limit ?? 100));
  const sql = `${EXTERNAL_THREAD_SELECT}
    ${where.length > 0 ? `WHERE ${where.join(" AND ")}` : ""}
    ORDER BY t.last_at DESC, t.id DESC LIMIT ?`;
  const rows = getDb().prepare(sql).all(...params, limit) as ExternalThreadRow[];
  return rows.map(rowToExternalThread);
}

export function listExternalMessages(threadId: number, limit = 200): ExternalMessage[] {
  const rows = getDb()
    .prepare(
      `SELECT * FROM external_messages WHERE thread_id = ?
       ORDER BY at ASC, id ASC LIMIT ?`,
    )
    .all(threadId, Math.max(1, Math.min(1000, limit))) as ExternalMessageRow[];
  return rows.map(rowToExternalMessage);
}

/** 완료 처리(done_at 기록) 또는 다시 열기(done_at 비움). 묶음이 없으면 false */
export function setExternalThreadStatus(
  id: number,
  status: ExternalThreadStatus,
  now: Date = new Date(),
): boolean {
  const result = getDb()
    .prepare("UPDATE external_threads SET status = ?, done_at = ? WHERE id = ?")
    .run(status, status === "done" ? now.toISOString() : null, id);
  return result.changes > 0;
}

/**
 * 외부 묶음 합치기. sourceIds 묶음의 메시지를 targetId 묶음으로 옮기고, 비게 된 원래 묶음 행을 지운다.
 * 크몽 알림에는 보낸 사람 정보가 없어 한 대화가 여러 묶음으로 쪼개진다 → 사람(또는 AI)이 나중에 합친다.
 * - 같은 채널끼리만 합친다 (크몽 + 숨고 섞기 금지)
 * - 대상 묶음의 first_at/last_at 은 합친 메시지 범위로, actionable 은 하나라도 참이면 참
 * - 메시지는 지우지 않는다 (thread_id 만 바꾼다). 지우는 건 메시지가 0건이 된 묶음 행뿐
 * 돌려주는 값: 옮긴 메시지 수. 검증 실패면 오류 문구
 */
export function mergeExternalThreads(
  targetId: number,
  sourceIds: number[],
): { moved: number } | { error: string } {
  const sources = [...new Set(sourceIds)].filter((id) => id !== targetId);
  if (sources.length === 0) return { error: "합칠 묶음을 골라 주세요." };
  const target = getExternalThread(targetId);
  if (!target) return { error: "대상 묶음을 찾지 못했어요." };
  for (const id of sources) {
    const source = getExternalThread(id);
    if (!source) return { error: `묶음 ${id} 을(를) 찾지 못했어요.` };
    if (source.channel !== target.channel) return { error: "같은 채널 묶음끼리만 합칠 수 있어요." };
  }
  const db = getDb();
  const marks = sources.map(() => "?").join(",");
  const run = db.transaction(() => {
    const moved = db
      .prepare(`UPDATE external_messages SET thread_id = ? WHERE thread_id IN (${marks})`)
      .run(targetId, ...sources).changes;
    db.prepare(
      `UPDATE external_threads SET
         first_at = MIN(first_at, COALESCE((SELECT MIN(first_at) FROM external_threads WHERE id IN (${marks})), first_at)),
         last_at  = MAX(last_at,  COALESCE((SELECT MAX(last_at)  FROM external_threads WHERE id IN (${marks})), last_at)),
         actionable = MAX(actionable, COALESCE((SELECT MAX(actionable) FROM external_threads WHERE id IN (${marks})), 0))
       WHERE id = ?`,
    ).run(...sources, ...sources, ...sources, targetId);
    // 메시지가 모두 옮겨진 원래 묶음 행만 지운다
    db.prepare(
      `DELETE FROM external_threads WHERE id IN (${marks})
         AND NOT EXISTS (SELECT 1 FROM external_messages m WHERE m.thread_id = external_threads.id)`,
    ).run(...sources);
    return { moved };
  });
  return run();
}

/**
 * 외부 묶음 제목 바꾸기 (예: "크몽 새 메시지" → 고객 이름). 빈 제목은 거부한다.
 * 크몽 알림엔 보낸 사람이 없어 제목이 전부 같으므로 사람·AI 가 나중에 이름을 단다
 */
export function renameExternalThread(id: number, title: string): boolean {
  const trimmed = title.trim().slice(0, 100);
  if (!trimmed) return false;
  return getDb().prepare("UPDATE external_threads SET title = ? WHERE id = ?").run(trimmed, id).changes > 0;
}

export function markExternalThreadNotified(id: number): void {
  getDb().prepare("UPDATE external_threads SET notified = 1 WHERE id = ?").run(id);
}

/**
 * 완료한 지 days 일이 지난 묶음과 그 메시지를 지운다.
 * foreign_keys 를 켜지 않은 DB 라 메시지를 먼저 지우고 묶음을 지운다 (한 트랜잭션).
 */
export function pruneDoneExternalThreads(days = 30, now: Date = new Date()): number {
  const db = getDb();
  const cutoff = new Date(now.getTime() - days * 86_400_000).toISOString();
  const run = db.transaction(() => {
    db.prepare(
      `DELETE FROM external_messages WHERE thread_id IN (
         SELECT id FROM external_threads
         WHERE status = 'done' AND COALESCE(done_at, last_at) < ?
       )`,
    ).run(cutoff);
    return db
      .prepare(
        "DELETE FROM external_threads WHERE status = 'done' AND COALESCE(done_at, last_at) < ?",
      )
      .run(cutoff).changes;
  });
  return run();
}

/** 수집기 이벤트 한 건 (시각은 ISO 문자열) */
export interface ExternalEventInput {
  recId: number;
  channel: ExternalChannel;
  chatId: string | null;
  title: string;
  body: string;
  at: string;
  actionable: boolean;
}

/** 알림 한 건을 가리키는 키 (rec_id 는 재사용되므로 받은 시각과 묶는다) */
export function externalEventKey(e: { recId: number; at: string }): string {
  return `${e.recId}|${e.at}`;
}

/** 크몽·숨고처럼 대화 ID 가 없는 알림을 한 묶음으로 보는 간격 (레이더 burstGap) */
export const EXTERNAL_BURST_GAP_SEC = 120;

/**
 * 수집기 이벤트를 묶음에 넣고 가져오기 커서를 한 트랜잭션으로 갱신한다 (레이더 Store.ingest 규칙).
 * - 카톡 + 방 번호: `kakao:<chatId>` 열린 묶음에 시간 제한 없이 이어 붙인다
 * - 그 밖(크몽·숨고, 방 번호 없는 카톡): 채널 이름 묶음 중 120초 안 + 같은 actionable 묶음에 붙인다
 * - 이미 저장한 (rec_id, at) 는 건너뛴다
 * 돌려주는 값: 새로 만든 묶음 id 목록, 실제로 저장한 알림 키 목록 (externalEventKey)
 */
export function ingestExternalEvents(
  events: ExternalEventInput[],
  cursor: { key: string; value: string },
): { created: number[]; insertedKeys: string[] } {
  const db = getDb();
  const run = db.transaction(() => {
    const created: number[] = [];
    const insertedKeys: string[] = [];
    for (const event of events) {
      if (hasExternalMessage(event.recId, event.at)) continue;
      const byRoom = event.channel === "kakao" && event.chatId !== null;
      const threadKey = byRoom ? `kakao:${event.chatId}` : event.channel;
      const sinceAt = new Date(
        new Date(event.at).getTime() - EXTERNAL_BURST_GAP_SEC * 1000,
      ).toISOString();
      const open = byRoom
        ? findOpenExternalThread(threadKey)
        : findOpenExternalThread(threadKey, { sinceAt, actionable: event.actionable });
      let threadId: number;
      if (open) {
        threadId = open.id;
      } else {
        threadId = createExternalThread({
          threadKey,
          channel: event.channel,
          chatId: event.chatId,
          title: event.title,
          actionable: event.actionable,
          at: event.at,
        });
        created.push(threadId);
      }
      if (appendExternalMessage({ threadId, recId: event.recId, body: event.body, at: event.at })) {
        insertedKeys.push(externalEventKey(event));
      }
    }
    setSetting(cursor.key, cursor.value);
    return { created, insertedKeys };
  });
  return run();
}

// ─── 외부 알림 병행 관찰 (건수만 — 제목·본문은 돌려주지 않는다) ──────────────

export type ExternalChannelCounts = Record<ExternalChannel, number>;

function emptyChannelCounts(): ExternalChannelCounts {
  return { kmong: 0, soomgo: 0, kakao: 0 };
}

function toChannelCounts(rows: Array<{ channel: string; n: number }>): ExternalChannelCounts {
  const counts = emptyChannelCounts();
  for (const row of rows) {
    if (row.channel === "kmong" || row.channel === "soomgo" || row.channel === "kakao") {
      counts[row.channel] = row.n;
    }
  }
  return counts;
}

/**
 * sinceIso 이후 채널별 건수. 시각은 toISOString 형식이라 문자열 비교로 충분하다.
 * - messages: 받은 메시지(알림) 수 (external_messages.at 기준)
 * - threads: 새로 생긴 묶음 수 (external_threads.first_at 기준)
 */
export function countExternalSince(sinceIso: string): {
  messages: ExternalChannelCounts;
  threads: ExternalChannelCounts;
} {
  const db = getDb();
  const messages = db
    .prepare(
      `SELECT t.channel AS channel, COUNT(*) AS n
       FROM external_messages m JOIN external_threads t ON t.id = m.thread_id
       WHERE m.at >= ? GROUP BY t.channel`,
    )
    .all(sinceIso) as Array<{ channel: string; n: number }>;
  const threads = db
    .prepare(
      `SELECT channel, COUNT(*) AS n FROM external_threads
       WHERE first_at >= ? GROUP BY channel`,
    )
    .all(sinceIso) as Array<{ channel: string; n: number }>;
  return { messages: toChannelCounts(messages), threads: toChannelCounts(threads) };
}

/** 지금 열려 있는 묶음 수 (채널별) */
export function countOpenExternalThreads(): ExternalChannelCounts {
  const rows = getDb()
    .prepare(
      "SELECT channel, COUNT(*) AS n FROM external_threads WHERE status = 'open' GROUP BY channel",
    )
    .all() as Array<{ channel: string; n: number }>;
  return toChannelCounts(rows);
}

// ─── auto_dispatch (고객 메시지 자동 처리 대기열) ────────────────────────────

export interface AutoDispatchRow {
  chat_id: string;
  room_name: string;
  first_seen_at: string;
  attempts: number;
  spawned_at: string | null;
  mode: string;
  updated_at: string;
  forced?: number;
}

/** 패널 '지금 실행' 표시 */
export function markAutoDispatchForced(chatId: string): void {
  getDb().prepare("UPDATE auto_dispatch SET forced = 1 WHERE chat_id = ?").run(chatId);
}

/** 대기열에 없을 때만 넣는다 (이미 기다리는 중이면 5분 창을 늘리지 않는다) */
export function enqueueAutoDispatch(chatId: string, roomName: string, now: Date): boolean {
  const iso = now.toISOString();
  const r = getDb()
    .prepare(
      `INSERT INTO auto_dispatch (chat_id, room_name, first_seen_at, updated_at) VALUES (?, ?, ?, ?)
       ON CONFLICT(chat_id) DO NOTHING`,
    )
    .run(chatId, roomName, iso, iso);
  return r.changes > 0;
}

export function listAutoDispatch(): AutoDispatchRow[] {
  return getDb().prepare("SELECT * FROM auto_dispatch ORDER BY first_seen_at ASC").all() as AutoDispatchRow[];
}

export function updateAutoDispatch(
  chatId: string,
  patch: { attempts?: number; spawned_at?: string | null; mode?: string },
): void {
  const row = getDb().prepare("SELECT * FROM auto_dispatch WHERE chat_id = ?").get(chatId) as AutoDispatchRow | undefined;
  if (!row) return;
  getDb()
    .prepare("UPDATE auto_dispatch SET attempts = ?, spawned_at = ?, mode = ?, updated_at = ? WHERE chat_id = ?")
    .run(
      patch.attempts ?? row.attempts,
      patch.spawned_at === undefined ? row.spawned_at : patch.spawned_at,
      patch.mode ?? row.mode,
      new Date().toISOString(),
      chatId,
    );
}

export function finishAutoDispatch(
  chatId: string,
  roomName: string,
  outcome: string,
  projectPath: string | null,
  detail: string,
): number {
  const db = getDb();
  db.prepare("DELETE FROM auto_dispatch WHERE chat_id = ?").run(chatId);
  const r = db.prepare(
    "INSERT INTO auto_dispatch_log (chat_id, room_name, outcome, project_path, detail, at) VALUES (?, ?, ?, ?, ?, ?)",
  ).run(chatId, roomName, outcome, projectPath, detail, new Date().toISOString());
  return Number(r.lastInsertRowid);
}

/** 세션에 넣은 줄을 끝날 때까지 지켜보게 표시한다. offset 은 넣기 직전 대화 기록 크기 */
export function watchDispatch(
  logId: number,
  w: { sessionId: string; cwd: string; where: string; offset: number },
): void {
  getDb()
    .prepare("UPDATE auto_dispatch_log SET session_id = ?, session_cwd = ?, where_label = ?, scan_offset = ? WHERE id = ?")
    .run(w.sessionId, w.cwd, w.where, w.offset, logId);
}

export interface DispatchWatchRow {
  id: number;
  chat_id: string;
  room_name: string;
  at: string;
  session_id: string;
  session_cwd: string;
  where_label: string | null;
  scan_offset: number;
  result_line: string | null;
  watch_started: number;
}

/** 아직 끝 알림을 안 보낸 지켜보기 줄 */
export function listDispatchWatches(): DispatchWatchRow[] {
  return getDb()
    .prepare(
      "SELECT id, chat_id, room_name, at, session_id, session_cwd, where_label, scan_offset, result_line, watch_started FROM auto_dispatch_log WHERE session_id IS NOT NULL AND notified_at IS NULL ORDER BY id ASC",
    )
    .all() as DispatchWatchRow[];
}

/** 어디까지 읽었는지, 지금까지 본 마지막 답 첫 줄, 넣은 프롬프트가 기록에 나왔는지를 남긴다 */
export function advanceDispatchWatch(id: number, offset: number, resultLine: string | null, started: boolean): void {
  getDb()
    .prepare("UPDATE auto_dispatch_log SET scan_offset = ?, result_line = ?, watch_started = ? WHERE id = ?")
    .run(offset, resultLine, started ? 1 : 0, id);
}

/** 지켜보기를 끝낸다 (value: 알림 보낸 시각 또는 'expired'). 기록 표에는 내용을 남기지 않으므로 결과 첫 줄은 지운다 */
export function closeDispatchWatch(id: number, value: string): void {
  getDb().prepare("UPDATE auto_dispatch_log SET notified_at = ?, result_line = NULL WHERE id = ?").run(value, id);
}

/** 이 방의 대기열 줄 (없으면 null) */
export function getAutoDispatchRow(chatId: string): AutoDispatchRow | null {
  return (getDb().prepare("SELECT * FROM auto_dispatch WHERE chat_id = ?").get(chatId) as AutoDispatchRow | undefined) ?? null;
}

/** 이 방의 처리 기록 (내용 없이 결과만), 최근 순 */
export function autoDispatchLogFor(chatId: string, limit = 5): { outcome: string; detail: string | null; at: string }[] {
  return getDb()
    .prepare("SELECT outcome, detail, at FROM auto_dispatch_log WHERE chat_id = ? ORDER BY id DESC LIMIT ?")
    .all(chatId, limit) as never;
}

/** 이 방에서 마지막으로 세션에 넣은(sent_*) 시각. 없으면 null */
export function lastSentDispatchAt(chatId: string): string | null {
  const r = getDb()
    .prepare("SELECT at FROM auto_dispatch_log WHERE chat_id = ? AND outcome LIKE 'sent_%' ORDER BY id DESC LIMIT 1")
    .get(chatId) as { at: string } | undefined;
  return r?.at ?? null;
}

/** 이 방에서 마지막으로 세션에 넣은 기록 (받은 세션·끝 알림 상태 포함, 내용 없음). 없으면 null */
export interface LastSentDispatch {
  at: string;
  detail: string | null;
  session_id: string | null;
  session_cwd: string | null;
  scan_offset: number | null;
  watch_started: number;
  notified_at: string | null;
}
export function lastSentDispatch(chatId: string): LastSentDispatch | null {
  return (
    (getDb()
      .prepare(
        "SELECT at, detail, session_id, session_cwd, scan_offset, watch_started, notified_at FROM auto_dispatch_log WHERE chat_id = ? AND outcome LIKE 'sent_%' ORDER BY id DESC LIMIT 1",
      )
      .get(chatId) as LastSentDispatch | undefined) ?? null
  );
}

export function recentAutoDispatchLog(limit = 30): {
  chat_id: string; room_name: string; outcome: string; project_path: string | null; detail: string | null; at: string;
}[] {
  return getDb()
    .prepare("SELECT chat_id, room_name, outcome, project_path, detail, at FROM auto_dispatch_log ORDER BY id DESC LIMIT ?")
    .all(limit) as never;
}
