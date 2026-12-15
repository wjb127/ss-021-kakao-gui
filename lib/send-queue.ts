// 보낼 문구 승인 대기열
// AI(에이전트)는 토큰으로 '올리기'만 한다. 보내기·고치기·버리기는 로그인한 관리자가 화면에서 누를 때만 된다.
// 올린 문구는 수정하지 않는다: 관리자가 고친 문구로 보낼 때는 화면에 보인 원문과 대조한 뒤, 고친 문구를 따로 남긴다.
import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { chmodSync, mkdirSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { getDb } from "./db";
import { getSetting, setSetting } from "./store";

export type SendQueueStatus =
  "pending" | "sending" | "sent" | "failed" | "discarded";

export interface SendQueueItem {
  id: number;
  chatId: string;
  roomName: string;
  text: string;
  /** 관리자가 고쳐서 보낸 경우 실제로 보낸 문구 */
  sentText: string | null;
  source: string;
  status: SendQueueStatus;
  createdAt: string;
  decidedAt: string | null;
  error: string | null;
}

interface Row {
  id: number;
  chat_id: string;
  room_name: string;
  text: string;
  sent_text: string | null;
  source: string;
  status: SendQueueStatus;
  created_at: string;
  decided_at: string | null;
  error: string | null;
}

/** 본문 상한 (카톡 한 번에 보낼 문구) */
export const MAX_TEXT = 4000;
/** 대기 상한: 무인 세션이 속아도 도배가 여기서 멈춘다 */
export const MAX_PENDING_TOTAL = 20;
export const MAX_PENDING_PER_CHAT = 3;

const TOKEN_KEY = "agent_send_token";

function db() {
  const d = getDb();
  d.exec(`CREATE TABLE IF NOT EXISTS send_queue (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    chat_id TEXT NOT NULL,
    room_name TEXT NOT NULL DEFAULT '',
    text TEXT NOT NULL,
    sent_text TEXT,
    source TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'pending',
    created_at TEXT NOT NULL,
    decided_at TEXT,
    error TEXT
  )`);
  d.exec(
    "CREATE INDEX IF NOT EXISTS idx_send_queue_status ON send_queue(status)",
  );
  return d;
}

function toItem(r: Row): SendQueueItem {
  return {
    id: r.id,
    chatId: r.chat_id,
    roomName: r.room_name,
    text: r.text,
    sentText: r.sent_text,
    source: r.source,
    status: r.status,
    createdAt: r.created_at,
    decidedAt: r.decided_at,
    error: r.error,
  };
}

const now = () => new Date().toISOString();

export function textHash(text: string) {
  return createHash("sha256").update(text, "utf8").digest("hex");
}

// ─── 토큰 ────────────────────────────────────────────────────────────────────

/** 스킬이 읽는 토큰 파일 (소유자만 읽기) */
export function tokenFilePath() {
  const dir =
    process.env.KAKAOGUI_DATA_DIR || path.join(os.homedir(), ".kakaocli");
  return path.join(dir, "agent-send-token");
}

/** 관리자가 화면에서 누를 때만 발급. 이전 토큰은 즉시 무효 */
export function issueAgentToken(): string {
  const token = randomBytes(32).toString("base64url");
  setSetting(TOKEN_KEY, token);
  const file = tokenFilePath();
  mkdirSync(path.dirname(file), { recursive: true });
  writeFileSync(file, token + "\n", { mode: 0o600 });
  chmodSync(file, 0o600);
  return token;
}

export function hasAgentToken() {
  const t = getSetting(TOKEN_KEY);
  return !!t && t.length >= 24;
}

/** null: 연동 꺼짐(토큰 미발급), false: 틀림, true: 맞음 */
export function checkAgentToken(authorization: string | null): boolean | null {
  const token = getSetting(TOKEN_KEY);
  if (!token || token.length < 24) return null;
  const auth = authorization ?? "";
  if (!auth.startsWith("Bearer ")) return false;
  const given = Buffer.from(auth.slice(7).trim());
  const want = Buffer.from(token);
  return given.length === want.length && timingSafeEqual(given, want);
}

// ─── 대기열 ──────────────────────────────────────────────────────────────────

export type EnqueueResult =
  | { ok: true; item: SendQueueItem; duplicate: boolean }
  | { ok: false; status: number; error: string };

export function enqueue(input: {
  chatId: string;
  roomName: string;
  text: string;
  source: string;
}): EnqueueResult {
  const d = db();
  const text = input.text.replace(/\r\n/g, "\n").trim();
  if (!text)
    return { ok: false, status: 400, error: "보낼 문구가 비어 있어요" };
  if (text.length > MAX_TEXT)
    return { ok: false, status: 400, error: `문구는 ${MAX_TEXT}자까지예요` };
  const same = d
    .prepare(
      "SELECT * FROM send_queue WHERE chat_id = ? AND text = ? AND status = 'pending' LIMIT 1",
    )
    .get(input.chatId, text) as Row | undefined;
  if (same) return { ok: true, item: toItem(same), duplicate: true };
  const total = (
    d
      .prepare("SELECT COUNT(*) AS n FROM send_queue WHERE status = 'pending'")
      .get() as { n: number }
  ).n;
  if (total >= MAX_PENDING_TOTAL)
    return {
      ok: false,
      status: 429,
      error: "승인 대기가 너무 많아요. 앱에서 먼저 정리해 주세요",
    };
  const perChat = (
    d
      .prepare(
        "SELECT COUNT(*) AS n FROM send_queue WHERE chat_id = ? AND status = 'pending'",
      )
      .get(input.chatId) as { n: number }
  ).n;
  if (perChat >= MAX_PENDING_PER_CHAT)
    return {
      ok: false,
      status: 429,
      error: "이 방에 승인 대기 문구가 이미 많아요",
    };
  const info = d
    .prepare(
      "INSERT INTO send_queue (chat_id, room_name, text, source, status, created_at) VALUES (?, ?, ?, ?, 'pending', ?)",
    )
    .run(input.chatId, input.roomName, text, input.source.slice(0, 200), now());
  return {
    ok: true,
    item: getItem(Number(info.lastInsertRowid))!,
    duplicate: false,
  };
}

export function getItem(id: number): SendQueueItem | null {
  const r = db().prepare("SELECT * FROM send_queue WHERE id = ?").get(id) as
    Row | undefined;
  return r ? toItem(r) : null;
}

/** 대기·발송 중·실패 전부 + 최근 처리 20건 */
export function listQueue(): {
  open: SendQueueItem[];
  recent: SendQueueItem[];
} {
  const d = db();
  const open = (
    d
      .prepare(
        "SELECT * FROM send_queue WHERE status IN ('pending','sending','failed') ORDER BY id ASC",
      )
      .all() as Row[]
  ).map(toItem);
  const recent = (
    d
      .prepare(
        "SELECT * FROM send_queue WHERE status IN ('sent','discarded') ORDER BY COALESCE(decided_at, created_at) DESC LIMIT 20",
      )
      .all() as Row[]
  ).map(toItem);
  return { open, recent };
}

export function pendingCount(): number {
  return (
    db()
      .prepare("SELECT COUNT(*) AS n FROM send_queue WHERE status = 'pending'")
      .get() as { n: number }
  ).n;
}

/**
 * 보내기 직전에 한 건을 잡는다. 대기(pending)인 것만, 동시에 두 화면에서 눌러도 한 번만 잡힌다.
 * 실패(failed)는 결과를 모를 수 있어 자동으로 다시 잡지 않는다 — 사람이 확인하고 버리거나 새로 올린다.
 */
export function claimForSend(id: number): boolean {
  const info = db()
    .prepare(
      "UPDATE send_queue SET status = 'sending', decided_at = ? WHERE id = ? AND status = 'pending'",
    )
    .run(now(), id);
  return info.changes === 1;
}

export function markSent(id: number, sentText: string, target: string) {
  db()
    .prepare(
      "UPDATE send_queue SET status = 'sent', sent_text = ?, room_name = CASE WHEN ? <> '' THEN ? ELSE room_name END, decided_at = ?, error = NULL WHERE id = ?",
    )
    .run(sentText, target, target, now(), id);
}

export function markFailed(id: number, error: string) {
  db()
    .prepare(
      "UPDATE send_queue SET status = 'failed', decided_at = ?, error = ? WHERE id = ?",
    )
    .run(now(), error.slice(0, 300), id);
}

/** 발송 전 단계에서 막힌 경우(설정 꺼짐 등)만 대기로 되돌린다. 헬퍼를 부른 뒤에는 되돌리지 않는다 */
export function releaseClaim(id: number) {
  db()
    .prepare(
      "UPDATE send_queue SET status = 'pending', decided_at = NULL WHERE id = ? AND status = 'sending'",
    )
    .run(id);
}

/** 버리기: 대기·실패, 그리고 결과를 모른 채 멈춘 발송 중 (목록에서 치우기만 한다) */
export function discard(id: number): boolean {
  const info = db()
    .prepare(
      "UPDATE send_queue SET status = 'discarded', decided_at = ? WHERE id = ? AND status IN ('pending','failed','sending')",
    )
    .run(now(), id);
  return info.changes === 1;
}
