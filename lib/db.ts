// SQLite 연결 및 스키마 초기화
import Database from "better-sqlite3";
import path from "node:path";
import os from "node:os";
import { mkdirSync } from "node:fs";
import { normalizeKakaoEvents } from "./kakao-events";
import type { Message } from "./types";

const DATA_DIR =
  process.env.KAKAOGUI_DATA_DIR || path.join(os.homedir(), ".kakaocli");
const DB_PATH = path.join(DATA_DIR, "kakao-gui.db");

let _db: Database.Database | null = null;

export function getDb(): Database.Database {
  if (_db) return _db;

  mkdirSync(DATA_DIR, { recursive: true });
  _db = new Database(DB_PATH);
  _db.pragma("journal_mode = WAL");
  _db.pragma("busy_timeout = 5000");

  migrateExternalMessagesDedupe(_db);

  _db.exec(`
    CREATE TABLE IF NOT EXISTS categories (
      chat_id TEXT PRIMARY KEY,
      category TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS analyses (
      chat_id     TEXT PRIMARY KEY,
      summary     TEXT NOT NULL,
      urgency     TEXT NOT NULL,
      todos       TEXT NOT NULL,
      next_action TEXT NOT NULL,
      analyzed_at TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS messages (
      id          TEXT PRIMARY KEY,
      chat_id     TEXT NOT NULL,
      sender_id   TEXT NOT NULL,
      sender_name TEXT,
      text        TEXT NOT NULL,
      is_from_me  INTEGER NOT NULL,
      timestamp   TEXT NOT NULL,
      type        TEXT NOT NULL,
      is_edited   INTEGER NOT NULL DEFAULT 0,
      is_deleted  INTEGER NOT NULL DEFAULT 0,
      deleted_at  TEXT,
      local_file_path TEXT,
      attachment_json TEXT,
      reply_message_id TEXT,
      reply_sender_id TEXT,
      reply_sender_name TEXT,
      reply_text TEXT,
      reply_type INTEGER
    );

    CREATE INDEX IF NOT EXISTS idx_messages_chat_id
      ON messages(chat_id);

    CREATE TABLE IF NOT EXISTS long_message_bodies (
      chat_id TEXT NOT NULL,
      message_id TEXT NOT NULL,
      source_hash TEXT NOT NULL,
      body TEXT NOT NULL,
      PRIMARY KEY (chat_id, message_id)
    );

    CREATE INDEX IF NOT EXISTS idx_messages_timestamp
      ON messages(chat_id, timestamp);

    CREATE INDEX IF NOT EXISTS idx_messages_cursor
      ON messages(chat_id, timestamp, id);

    CREATE TABLE IF NOT EXISTS manual_chats (
      id            TEXT PRIMARY KEY,
      display_name  TEXT NOT NULL,
      created_at    TEXT NOT NULL,
      last_message_at TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS memos (
      chat_id TEXT PRIMARY KEY,
      content TEXT NOT NULL,
      updated_at TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS project_paths (
      id           INTEGER PRIMARY KEY AUTOINCREMENT,
      chat_id      TEXT NOT NULL,
      project_path TEXT NOT NULL,
      UNIQUE(chat_id, project_path)
    );

    -- 폴링 워커가 마지막으로 본 메시지 timestamp 추적 (chat_id별)
    CREATE TABLE IF NOT EXISTS last_seen (
      chat_id   TEXT PRIMARY KEY,
      timestamp TEXT NOT NULL
    );

    -- 앱 전역 설정 (ntfy 토픽, 활성화 여부 등)
    CREATE TABLE IF NOT EXISTS app_settings (
      key   TEXT PRIMARY KEY,
      value TEXT NOT NULL
    );

    -- Claude Code 원격 실행 기록
    CREATE TABLE IF NOT EXISTS claude_runs (
      id           TEXT PRIMARY KEY,
      chat_id      TEXT NOT NULL,
      project_path TEXT NOT NULL,
      prompt       TEXT NOT NULL,
      output       TEXT NOT NULL DEFAULT '',
      status       TEXT NOT NULL,           -- running | success | error
      exit_code    INTEGER,
      started_at   TEXT NOT NULL,
      finished_at  TEXT
    );

    CREATE INDEX IF NOT EXISTS idx_claude_runs_chat
      ON claude_runs(chat_id, started_at DESC);

    -- 인박스 자체 다운로드 추적 (kakaocli DB 의 localFilePath 와 별개)
    CREATE TABLE IF NOT EXISTS downloads (
      message_id    TEXT PRIMARY KEY,
      chat_id       TEXT NOT NULL,
      file_path     TEXT NOT NULL,
      url           TEXT NOT NULL,
      size          INTEGER,
      downloaded_at TEXT NOT NULL
    );

    CREATE INDEX IF NOT EXISTS idx_downloads_chat
      ON downloads(chat_id);

    -- 고객 요청 (카톡에서 자동 추출된 수정/작업 요청)
    CREATE TABLE IF NOT EXISTS requests (
      id            TEXT PRIMARY KEY,
      chat_id       TEXT NOT NULL,
      source_msg_id TEXT,                    -- 출처 메시지 (추적용)
      title         TEXT NOT NULL,           -- 요청 한 줄 요약
      detail        TEXT NOT NULL DEFAULT '',-- 원문 발췌
      kind          TEXT NOT NULL,           -- fix|feature|asset|question|payment|info
      status        TEXT NOT NULL,           -- open|in_progress|done|dismissed
      project_path  TEXT,                    -- 매칭된 프로젝트 (다음 단계에서 사용)
      confidence    REAL,                    -- 추출 신뢰도 0~1
      run_id        TEXT,                    -- claude_runs 연결 (다음 단계에서 사용)
      created_at    TEXT NOT NULL,
      updated_at    TEXT NOT NULL
    );

    CREATE INDEX IF NOT EXISTS idx_requests_chat
      ON requests(chat_id, status);

    CREATE INDEX IF NOT EXISTS idx_requests_status
      ON requests(status, created_at DESC);

    -- 요청 추출 커서 (chat별로 어디까지 추출했는지)
    CREATE TABLE IF NOT EXISTS extract_state (
      chat_id           TEXT PRIMARY KEY,
      last_msg_ts       TEXT,                -- 마지막으로 추출에 포함한 메시지 timestamp
      last_extracted_at TEXT NOT NULL
    );

    -- 외부 알림 묶음 (수집기가 macOS 알림 DB 에서 읽은 크몽·숨고·카톡 알림)
    -- 시각은 ISO 문자열(UTC). 완료 후 30일 지나면 워커가 지운다
    CREATE TABLE IF NOT EXISTS external_threads (
      id         INTEGER PRIMARY KEY AUTOINCREMENT,
      thread_key TEXT NOT NULL,              -- kakao:<chatId> | kmong | soomgo
      channel    TEXT NOT NULL CHECK (channel IN ('kmong','soomgo','kakao')),
      chat_id    TEXT,                       -- 카톡 방 번호 (크몽·숨고는 NULL)
      title      TEXT NOT NULL,
      actionable INTEGER NOT NULL DEFAULT 1,   -- 광고·공지성 알림이면 0 (레이더 wants_draft)
      status     TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','done')),
      first_at   TEXT NOT NULL,
      last_at    TEXT NOT NULL,
      done_at    TEXT,
      notified   INTEGER NOT NULL DEFAULT 0
    );

    CREATE INDEX IF NOT EXISTS idx_external_threads_key
      ON external_threads(thread_key, status, last_at);

    CREATE INDEX IF NOT EXISTS idx_external_threads_status
      ON external_threads(status, last_at DESC);

    -- 외부 알림 메시지
    -- 중복 판정 = (rec_id, at). rec_id(macOS 알림 DB 번호)는 알림 DB 가 초기화되면
    -- 다시 작은 수부터 시작해 옛 알림 번호와 겹친다. 번호만으로 막으면 새 알림이 조용히 버려진다
    -- (Reply Radar 크몽 누락 실측 2026-11-30). 받은 시각까지 같아야 같은 알림으로 본다.
    CREATE TABLE IF NOT EXISTS external_messages (
      id        INTEGER PRIMARY KEY AUTOINCREMENT,
      thread_id INTEGER NOT NULL,
      rec_id    INTEGER NOT NULL,
      body      TEXT NOT NULL,
      at        TEXT NOT NULL,
      UNIQUE (rec_id, at)
    );

    CREATE INDEX IF NOT EXISTS idx_external_messages_thread
      ON external_messages(thread_id, at);
  `);

  const messageColumns = new Set(
    (
      _db.prepare("PRAGMA table_info(messages)").all() as Array<{
        name: string;
      }>
    ).map((column) => column.name),
  );
  const missingColumns: Array<[string, string]> = [
    ["is_edited", "INTEGER NOT NULL DEFAULT 0"],
    ["is_deleted", "INTEGER NOT NULL DEFAULT 0"],
    ["deleted_at", "TEXT"],
    ["sender_name", "TEXT"],
    ["local_file_path", "TEXT"],
    ["attachment_json", "TEXT"],
    ["reply_message_id", "TEXT"],
    ["reply_sender_id", "TEXT"],
    ["reply_sender_name", "TEXT"],
    ["reply_text", "TEXT"],
    ["reply_type", "INTEGER"],
  ];
  for (const [name, definition] of missingColumns) {
    if (!messageColumns.has(name)) {
      _db.exec(`ALTER TABLE messages ADD COLUMN ${name} ${definition}`);
    }
  }

  // 메일 부가 정보: 제목·원문 HTML·답장에 쓸 헤더. 메시지 목록 API 에는 싣지 않고 /api/mail 로만 준다
  _db.exec(`CREATE TABLE IF NOT EXISTS mail_meta (
    message_id     TEXT PRIMARY KEY,
    chat_id        TEXT NOT NULL,
    account        TEXT NOT NULL,
    subject        TEXT NOT NULL DEFAULT '',
    from_addr      TEXT NOT NULL DEFAULT '',
    from_name      TEXT NOT NULL DEFAULT '',
    reply_to       TEXT NOT NULL DEFAULT '',
    rfc_message_id TEXT NOT NULL DEFAULT '',
    refs           TEXT NOT NULL DEFAULT '',
    html           TEXT,
    html_truncated INTEGER NOT NULL DEFAULT 0
  )`);
  _db.exec("CREATE INDEX IF NOT EXISTS idx_mail_meta_chat ON mail_meta(chat_id)");

  // 고객 메시지 자동 처리: 고객 방에 새 메시지가 오면 5분 모은 뒤 프로젝트 Claude 세션에 넘긴다.
  // 대기 중인 방 1줄. 처리(성공·포기)하면 지운다. 메시지 내용은 저장하지 않는다
  _db.exec(`CREATE TABLE IF NOT EXISTS auto_dispatch (
    chat_id TEXT PRIMARY KEY,
    room_name TEXT NOT NULL DEFAULT '',
    first_seen_at TEXT NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
    spawned_at TEXT,
    mode TEXT NOT NULL DEFAULT 'st',
    updated_at TEXT NOT NULL
  )`);
  // sort_order: 연결 프로젝트 순서 (0 = 1순위 = 자동 처리 대상). 비어 있으면 맨 뒤, 그다음 추가 순
  {
    const cols = new Set((_db.prepare("PRAGMA table_info(project_paths)").all() as { name: string }[]).map((c) => c.name));
    if (!cols.has("sort_order")) _db.exec("ALTER TABLE project_paths ADD COLUMN sort_order INTEGER");
  }
  // forced: 패널 '지금 실행'으로 넣은 줄 (마지막이 내 메시지여도 직전 대화를 넣는다)
  {
    const cols = new Set((_db.prepare("PRAGMA table_info(auto_dispatch)").all() as { name: string }[]).map((c) => c.name));
    if (!cols.has("forced")) _db.exec("ALTER TABLE auto_dispatch ADD COLUMN forced INTEGER NOT NULL DEFAULT 0");
  }
  // 처리 기록 (내용 없이 결과만)
  _db.exec(`CREATE TABLE IF NOT EXISTS auto_dispatch_log (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    chat_id TEXT NOT NULL,
    room_name TEXT NOT NULL DEFAULT '',
    outcome TEXT NOT NULL,
    project_path TEXT,
    detail TEXT,
    at TEXT NOT NULL
  )`);
  // 세션에 넣은 줄을 끝날 때까지 지켜보는 칸 (session_id 가 있는 줄만 지켜본다. 예전 줄은 비어 있어 알림이 안 간다)
  // scan_offset: 대화 기록(jsonl)에서 어디까지 읽었는지, result_line: 지금까지 본 마지막 답의 첫 줄(알림 뒤 지움),
  // watch_started: 넣은 프롬프트가 기록에 나왔는지, notified_at: 알림 보낸 시각(또는 expired)
  {
    const cols = new Set((_db.prepare("PRAGMA table_info(auto_dispatch_log)").all() as { name: string }[]).map((c) => c.name));
    if (!cols.has("session_id")) _db.exec("ALTER TABLE auto_dispatch_log ADD COLUMN session_id TEXT");
    if (!cols.has("session_cwd")) _db.exec("ALTER TABLE auto_dispatch_log ADD COLUMN session_cwd TEXT");
    if (!cols.has("where_label")) _db.exec("ALTER TABLE auto_dispatch_log ADD COLUMN where_label TEXT");
    if (!cols.has("scan_offset")) _db.exec("ALTER TABLE auto_dispatch_log ADD COLUMN scan_offset INTEGER");
    if (!cols.has("result_line")) _db.exec("ALTER TABLE auto_dispatch_log ADD COLUMN result_line TEXT");
    if (!cols.has("notified_at")) _db.exec("ALTER TABLE auto_dispatch_log ADD COLUMN notified_at TEXT");
    if (!cols.has("watch_started")) _db.exec("ALTER TABLE auto_dispatch_log ADD COLUMN watch_started INTEGER NOT NULL DEFAULT 0");
  }

  // 문자 방 읽은 시각. 표를 처음 만들 때 이미 있던 문자 방은 지금까지 읽은 것으로 둔다
  // (첫 가져오기 30일치가 전부 안 읽음으로 뜨지 않게). 그 뒤 새로 생긴 방은 행이 없어 전부 안 읽음이다
  if (
    !_db
      .prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'sms_reads'")
      .get()
  ) {
    _db.exec("CREATE TABLE IF NOT EXISTS sms_reads (chat_id TEXT PRIMARY KEY, read_at TEXT NOT NULL)");
    _db
      .prepare(
        "INSERT OR IGNORE INTO sms_reads (chat_id, read_at) SELECT id, ? FROM manual_chats WHERE id LIKE 'manual_sms_%'",
      )
      .run(new Date().toISOString().replace(/\.\d{3}Z$/, "Z"));
  }

  // 기존 캐시 변환은 한 번만 실행한다. 매 부팅의 전체 메시지 스캔은
  // launchd 백그라운드 I/O 제한 아래에서 모든 HTTP 응답을 지연시킨다.
  const eventMigrationKey = "migration:kakao-events:v1";
  if (
    _db
      .prepare("SELECT 1 FROM app_settings WHERE key = ?")
      .get(eventMigrationKey)
  ) {
    return _db;
  }
  const eventChatRows = _db
    .prepare(
      `SELECT DISTINCT chat_id FROM messages
     WHERE type = 'system' AND json_valid(text)
       AND json_type(text, '$.feedType') IS NOT NULL`,
    )
    .all() as Array<{ chat_id: string }>;
  const selectChatMessages = _db.prepare(
    "SELECT * FROM messages WHERE chat_id = ? ORDER BY timestamp ASC",
  );
  const removeMessage = _db.prepare("DELETE FROM messages WHERE id = ?");
  const updateMessage = _db.prepare(
    `UPDATE messages
     SET text = ?, type = ?, is_edited = ?, is_deleted = ?,
         deleted_at = COALESCE(deleted_at, ?)
     WHERE id = ?`,
  );
  const normalizeCached = _db.transaction((chatIds: string[]) => {
    for (const chatId of chatIds) {
      const rows = selectChatMessages.all(chatId) as Array<{
        id: string;
        chat_id: string;
        sender_id: string;
        text: string;
        is_from_me: number;
        timestamp: string;
        type: string;
        is_edited: number;
        is_deleted: number;
        deleted_at: string | null;
      }>;
      const originalIds = new Set(rows.map((row) => row.id));
      const normalized = normalizeKakaoEvents(
        rows.map((row): Message => ({
          id: row.id,
          chat_id: row.chat_id,
          sender_id: row.sender_id,
          text: row.text,
          is_from_me: row.is_from_me === 1,
          timestamp: row.timestamp,
          type: row.type,
          is_edited: row.is_edited === 1,
          is_deleted: row.is_deleted === 1,
          deleted_at: row.deleted_at ?? undefined,
        })),
      );
      const normalizedIds = new Set(normalized.map((message) => message.id));
      for (const id of originalIds) {
        if (!normalizedIds.has(id)) removeMessage.run(id);
      }
      for (const message of normalized) {
        updateMessage.run(
          message.text,
          message.type,
          message.is_edited ? 1 : 0,
          message.is_deleted ? 1 : 0,
          message.deleted_at ?? null,
          message.id,
        );
      }
    }
    _db!
      .prepare("INSERT INTO app_settings (key, value) VALUES (?, ?)")
      .run(eventMigrationKey, "done");
  });
  normalizeCached(eventChatRows.map((row) => row.chat_id));

  return _db;
}

/**
 * external_messages 옛 스키마(rec_id 단독 UNIQUE) → (rec_id, at) UNIQUE 이전.
 * SQLite 는 UNIQUE 제약을 ALTER 로 못 바꾸므로 옛 표 이름을 바꿔 두고(external_messages_v1),
 * 새 표를 만든 뒤 행을 옮긴다. 옛 표는 지우지 않는다(DROP 은 사람이 직접).
 * getDb() 의 CREATE TABLE 보다 먼저 불러야 새 정의로 만들어진다.
 */
function migrateExternalMessagesDedupe(db: Database.Database) {
  const row = db
    .prepare("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'external_messages'")
    .get() as { sql: string } | undefined;
  if (!row || !/rec_id\s+INTEGER\s+NOT\s+NULL\s+UNIQUE/i.test(row.sql)) return;
  const legacyExists = db
    .prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'external_messages_v1'")
    .get();
  if (legacyExists) {
    console.error("[db] external_messages_v1 이 이미 있어 중복 판정 이전을 건너뜀");
    return;
  }
  db.transaction(() => {
    db.exec(`
      DROP INDEX IF EXISTS idx_external_messages_thread;
      ALTER TABLE external_messages RENAME TO external_messages_v1;
      CREATE TABLE external_messages (
        id        INTEGER PRIMARY KEY AUTOINCREMENT,
        thread_id INTEGER NOT NULL,
        rec_id    INTEGER NOT NULL,
        body      TEXT NOT NULL,
        at        TEXT NOT NULL,
        UNIQUE (rec_id, at)
      );
      INSERT OR IGNORE INTO external_messages (id, thread_id, rec_id, body, at)
        SELECT id, thread_id, rec_id, body, at FROM external_messages_v1;
    `);
  })();
  console.log("[db] external_messages 중복 판정을 (rec_id, at) 으로 이전함 (옛 표: external_messages_v1)");
}
