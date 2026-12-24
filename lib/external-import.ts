// 수집기 DB(~/.kakaocli/collector.db) → 인박스 external_* 표 가져오기 + 크몽·숨고 새 묶음 텔레그램 알림
// - 수집기 DB 는 inbox-collector 만 쓴다. 여기서는 읽기 전용으로만 연다 (kakao-gui.db 쓰기는 store.ts 경유)
// - 가져오기 커서는 수집기 events.id (rec_id 는 알림 DB 초기화 때 다시 작아진다)
// - 카톡 이벤트는 인박스 categories 로 잡담(casual)방이면 버린다
// ★ 고객 내용(제목·본문)은 로그에 찍지 않는다. 텔레그램에는 maskText 를 거친 사본만 싣는다

import Database from "better-sqlite3";
import { existsSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  externalEventKey,
  getCategories,
  getExternalThread,
  getSetting,
  ingestExternalEvents,
  listExternalMessages,
  markExternalThreadNotified,
  type ExternalEventInput,
} from "./store";
import { sendPush } from "./telegram";
import { maskText, maskedRecentText } from "./masker";
import { kmongCollectorHealthy } from "./kmong-import";
import type { ExternalChannel } from "./types";

const CURSOR_KEY = "external_import_cursor";
/** 한 번에 읽는 이벤트 수와 한 tick 의 상한 (밀린 이벤트는 다음 tick 에 이어서) */
const BATCH_SIZE = 500;
const MAX_PER_TICK = 5000;
/**
 * 이보다 오래된 묶음·알림은 새로 가져와도 알리지 않는다 (서버 재시작·밀린 가져오기 때 알림 폭주 방지).
 * 폴링 주기가 길면(최대 600초) 그 2배까지 늘려 정상 이벤트를 놓치지 않게 한다
 */
const DEFAULT_NOTIFY_MAX_AGE_MS = 10 * 60 * 1000;

const CHANNEL_LABEL: Record<ExternalChannel, string> = {
  kmong: "크몽",
  soomgo: "숨고",
  kakao: "카톡",
};

export function collectorDbPath(): string {
  return (
    process.env.INBOX_COLLECTOR_DB ||
    path.join(os.homedir(), ".kakaocli", "collector.db")
  );
}

interface CollectorEventRow {
  id: number;
  rec_id: number;
  channel: string;
  title: string | null;
  body: string | null;
  at: number;
  chat_id: string | null;
  actionable: number;
}

function isChannel(value: string): value is ExternalChannel {
  return value === "kmong" || value === "soomgo" || value === "kakao";
}

/** 수집기 알림 시각(유닉스 초) → ISO 문자열. 이상한 값이면 null */
function toIso(seconds: number): string | null {
  const ms = Number(seconds) * 1000;
  if (!Number.isFinite(ms) || ms <= 0) return null;
  return new Date(ms).toISOString();
}

function readCursor(): number {
  const n = parseInt(getSetting(CURSOR_KEY) ?? "0", 10);
  return Number.isFinite(n) && n > 0 ? n : 0;
}

/** 수집기 DB 에서 커서 뒤 이벤트를 읽는다. DB 가 없으면 null */
function readCollectorEvents(): {
  rows: CollectorEventRow[];
  lastId: number;
} | null {
  const dbPath = collectorDbPath();
  if (!existsSync(dbPath)) return null;
  const db = new Database(dbPath, {
    readonly: true,
    fileMustExist: true,
    timeout: 1000,
  });
  try {
    let cursor = readCursor();
    const maxId = (
      db.prepare("SELECT COALESCE(MAX(id), 0) AS m FROM events").get() as {
        m: number;
      }
    ).m;
    // 수집기 DB 를 새로 만들면 id 가 처음부터 다시 시작한다 → 커서를 되돌린다 (중복은 rec_id+받은 시각으로 막힘)
    if (maxId < cursor) {
      console.log(
        `[external] 수집기 DB 번호가 줄어 커서를 처음으로 되돌림 (${cursor} → 0)`,
      );
      cursor = 0;
    }
    const stmt = db.prepare(
      `SELECT id, rec_id, channel, title, body, at, chat_id, actionable
       FROM events WHERE id > ? ORDER BY id LIMIT ?`,
    );
    const rows: CollectorEventRow[] = [];
    let lastId = cursor;
    while (rows.length < MAX_PER_TICK) {
      const page = stmt.all(lastId, BATCH_SIZE) as CollectorEventRow[];
      if (page.length === 0) break;
      rows.push(...page);
      lastId = page[page.length - 1].id;
      if (page.length < BATCH_SIZE) break;
    }
    return { rows, lastId };
  } finally {
    db.close();
  }
}

export interface ExternalImportResult {
  read: number;
  imported: number;
  dropped: number;
  created: number;
  pushed: number;
}

/**
 * 한 번 가져온다. 워커 tick 마다 worker_enabled 와 무관하게 부른다.
 * 알림은 external_notify_enabled === "1" 일 때만 보낸다.
 * - 크몽·숨고: 이번에 새로 생긴 묶음 (120초 안 연속 알림은 같은 묶음이라 다시 안 알림)
 * - 카톡: 카테고리가 없는(미분류) 방에 이번에 들어온 알림을 방별로 한 통씩. 고객방은 기존 카톡 폴링 알림이 맡고, 잡담·봇방은 알리지 않는다
 */
export async function importExternalEvents(
  now: Date = new Date(),
  opts: { pollIntervalMs?: number } = {},
): Promise<ExternalImportResult> {
  const maxAgeMs = Math.max(DEFAULT_NOTIFY_MAX_AGE_MS, 2 * (opts.pollIntervalMs ?? 0));
  const result: ExternalImportResult = {
    read: 0,
    imported: 0,
    dropped: 0,
    created: 0,
    pushed: 0,
  };
  const read = readCollectorEvents();
  if (!read) return result;
  result.read = read.rows.length;
  if (read.rows.length === 0) {
    // 커서 되돌림만 있었던 경우도 저장
    if (String(read.lastId) !== (getSetting(CURSOR_KEY) ?? "0")) {
      ingestExternalEvents([], { key: CURSOR_KEY, value: String(read.lastId) });
    }
    return result;
  }

  const categories = await getCategories();
  const events: ExternalEventInput[] = [];
  for (const row of read.rows) {
    const at = toIso(row.at);
    if (!isChannel(row.channel) || at === null) {
      result.dropped += 1;
      continue;
    }
    const chatId = row.chat_id ? String(row.chat_id) : null;
    // 잡담방 카톡은 저장하지 않는다 (레이더와 같음)
    if (row.channel === "kakao" && chatId && categories[chatId] === "casual") {
      result.dropped += 1;
      continue;
    }
    events.push({
      recId: Number(row.rec_id),
      channel: row.channel,
      chatId,
      title: row.title ?? "",
      body: row.body ?? "",
      at,
      actionable: row.actionable === 1,
    });
  }
  result.imported = events.length;

  const { created, insertedKeys } = ingestExternalEvents(events, {
    key: CURSOR_KEY,
    value: String(read.lastId),
  });
  result.created = created.length;

  if (getSetting("external_notify_enabled") === "1") {
    for (const id of created) {
      if (await notifyNewThread(id, now, maxAgeMs)) result.pushed += 1;
    }
    // 이번에 실제로 저장한 알림만 (커서 되돌림 뒤 이미 있던 알림을 다시 알리지 않게)
    const inserted = new Set(insertedKeys);
    result.pushed += await notifyUnclassifiedKakao(
      events.filter((e) => inserted.has(externalEventKey(e))),
      categories,
      now,
      maxAgeMs,
    );
  }
  return result;
}

/** 미분류 카톡방 알림. 수집기 경로라 카톡 알림을 끈(무음) 방은 애초에 들어오지 않는다 */
async function notifyUnclassifiedKakao(
  events: ExternalEventInput[],
  categories: Record<string, string>,
  now: Date,
  maxAgeMs: number,
): Promise<number> {
  const rooms = new Map<string, { title: string; chatId: string | null; bodies: string[] }>();
  for (const event of events) {
    if (event.channel !== "kakao") continue;
    if (event.chatId && categories[event.chatId]) continue; // client·casual·bot 은 제외
    if (now.getTime() - new Date(event.at).getTime() > maxAgeMs) continue;
    const key = event.chatId ?? `title:${event.title}`;
    const room = rooms.get(key) ?? { title: event.title, chatId: event.chatId, bodies: [] };
    room.bodies.push(event.body);
    rooms.set(key, room);
  }
  if (rooms.size === 0) return 0;

  const baseUrl = getSetting("app_url") || "http://localhost:3032";
  let pushed = 0;
  for (const room of rooms.values()) {
    const sent = await sendPush({
      title: "카톡 새 메시지 (미분류 방)",
      message: `방: ${maskText(room.title || "(알 수 없음)")}\n\n받은 메시지:\n${maskedRecentText(room.bodies)}`,
      click: room.chatId ? `${baseUrl}/?chat=${encodeURIComponent(room.chatId)}` : undefined,
      priority: "default",
    });
    if (sent) pushed += 1;
    else console.error("[external] 텔레그램 알림 실패 (미분류 카톡방)");
  }
  return pushed;
}

/** 새로 생긴 크몽·숨고 묶음 하나를 알린다 */
async function notifyNewThread(
  threadId: number,
  now: Date,
  maxAgeMs: number,
): Promise<boolean> {
  const thread = getExternalThread(threadId);
  if (!thread || thread.channel === "kakao") return false;
  // 광고·공지성 알림은 알리지 않는다 (레이더 wants_draft = false)
  if (!thread.actionable || thread.notified) return false;
  // 크몽 수집기가 정상이면 크몽 방(manual_kmong_*)에서 상대 이름으로 알림이 가므로 중복 알림을 막는다
  if (thread.channel === "kmong" && kmongCollectorHealthy(now.getTime())) {
    markExternalThreadNotified(thread.id);
    return false;
  }
  if (now.getTime() - new Date(thread.lastAt).getTime() > maxAgeMs)
    return false;

  const bodies = listExternalMessages(thread.id, 20).map((m) => m.body);
  const summary = maskedRecentText(bodies);
  const sent = await sendPush({
    title: `${CHANNEL_LABEL[thread.channel]} 새 메시지`,
    message: summary
      ? `받은 메시지:\n${summary}`
      : "새 메시지가 왔어요. 사이트에서 확인하세요.",
    priority: "default",
  });
  // 실패해도 표시한다 (텔레그램 꺼짐·오류 때 매 tick 재시도로 쌓이지 않게)
  markExternalThreadNotified(thread.id);
  if (!sent) console.error(`[external] 텔레그램 알림 실패 (묶음 ${thread.id})`);
  return sent;
}

// ─── 병행 관찰용 수집기 상태 (GET /api/external/status). 건수·상태만, 제목·본문은 읽지 않는다 ───

export type CollectorChannelCounts = Record<ExternalChannel, number>;

export interface CollectorStatus {
  path: string;
  exists: boolean;
  /** 마지막 루프 시각 (ISO). 수집기는 3초마다 갱신한다 */
  heartbeatAt: string | null;
  heartbeatAgeSec: number | null;
  /** 빈 문자열이면 정상. 권한이 없으면 "authorization denied" 류 */
  sourceError: string | null;
  startedAt: string | null;
  version: string | null;
  lastRecId: number | null;
  maxEventId: number | null;
  /** 수집기 DB 에 남은 이벤트 (보관 7일) — 알림 시각(at) 기준 채널별 건수 */
  events: { last24h: CollectorChannelCounts; last7d: CollectorChannelCounts } | null;
  /** 인박스가 어디까지 가져왔는지 (수집기 events.id) */
  importCursor: number;
  /** 수집기 DB 를 열거나 읽다 난 오류 (없으면 null) */
  readError: string | null;
}

function emptyCollectorCounts(): CollectorChannelCounts {
  return { kmong: 0, soomgo: 0, kakao: 0 };
}

function secondsToIso(value: string | undefined): string | null {
  if (value === undefined || value.trim() === "") return null;
  return toIso(Number(value));
}

export function readCollectorStatus(now: Date = new Date()): CollectorStatus {
  const dbPath = collectorDbPath();
  const status: CollectorStatus = {
    path: dbPath,
    exists: existsSync(dbPath),
    heartbeatAt: null,
    heartbeatAgeSec: null,
    sourceError: null,
    startedAt: null,
    version: null,
    lastRecId: null,
    maxEventId: null,
    events: null,
    importCursor: readCursor(),
    readError: null,
  };
  if (!status.exists) return status;

  let db: Database.Database | null = null;
  try {
    db = new Database(dbPath, { readonly: true, fileMustExist: true, timeout: 1000 });
    const meta = new Map(
      (db.prepare("SELECT key, value FROM meta").all() as Array<{ key: string; value: string }>).map(
        (row) => [row.key, String(row.value ?? "")],
      ),
    );
    status.heartbeatAt = secondsToIso(meta.get("heartbeat"));
    if (status.heartbeatAt) {
      status.heartbeatAgeSec = Math.max(
        0,
        Math.round((now.getTime() - Date.parse(status.heartbeatAt)) / 1000),
      );
    }
    status.sourceError = meta.get("source_error") ?? null;
    status.startedAt = secondsToIso(meta.get("started_at"));
    status.version = meta.get("version") ?? null;
    const lastRecId = parseInt(meta.get("last_rec_id") ?? "", 10);
    status.lastRecId = Number.isFinite(lastRecId) ? lastRecId : null;
    status.maxEventId = (
      db.prepare("SELECT COALESCE(MAX(id), 0) AS m FROM events").get() as { m: number }
    ).m;

    const nowSec = now.getTime() / 1000;
    const countSince = (sinceSec: number): CollectorChannelCounts => {
      const counts = emptyCollectorCounts();
      const rows = db!
        .prepare("SELECT channel, COUNT(*) AS n FROM events WHERE at >= ? GROUP BY channel")
        .all(sinceSec) as Array<{ channel: string; n: number }>;
      for (const row of rows) {
        if (isChannel(row.channel)) counts[row.channel] = row.n;
      }
      return counts;
    };
    status.events = {
      last24h: countSince(nowSec - 86_400),
      last7d: countSince(nowSec - 7 * 86_400),
    };
  } catch (error) {
    // SQLite 오류 문구만 (고객 내용은 들어가지 않는다)
    status.readError = error instanceof Error ? error.message : String(error);
  } finally {
    db?.close();
  }
  return status;
}
