// 크몽 수집기 DB(~/.kakaocli/kmong.db) km_messages → 인박스 크몽 대화방(manual_kmong_*) 가져오기
// - 수집기(scripts/kmong-collector.py)가 ego lite 로 크몽 메시지함 API 를 조회해 쌓는다. 여기서는 읽기 전용으로만 연다
// - 크몽 대화 하나 = 대화방 하나. '크몽' 채널로 잡히고(lib/channel.ts) 카톡 발송은 막힌다 (manual_ 접두사)
// - 크몽 방은 기본이 고객(client): 새로 생긴 방은 고객으로 둔다 (사람이 잡담 등으로 바꾸면 그대로 둔다)
// - 고객(client)으로 분류한 방의 새 메시지만 텔레그램 봇으로 알리고 자동 처리에 넘긴다 (문자 가져오기와 같은 규칙)
// - 처음 생긴 방은 알림 기준 시간보다 오래된 메시지를 읽음으로 둔다 (30일치 메우기가 안 읽음으로 쌓이지 않게)
// ★ 메시지 내용·이름은 로그에 찍지 않는다

import Database from "better-sqlite3";
import { existsSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  getCategories,
  getSetting,
  hasManualChat,
  defaultKmongRoomsToClient,
  markSmsReadUntil,
  setCategoryIfMissing,
  setSetting,
  upsertMessages,
  upsertSmsChat,
} from "./store";
import { sendPush } from "./telegram";
import { noteClientIncoming } from "./auto-dispatch";
import type { Message } from "./types";

const CURSOR_KEY = "kmong_import_cursor";
const BATCH_SIZE = 1000;
/** 이보다 오래된 메시지는 알리지 않는다 (첫 메우기·서버 재시작 때 알림 폭주 방지) */
const DEFAULT_NOTIFY_MAX_AGE_MS = 10 * 60 * 1000;
export const KMONG_CHAT_PREFIX = "manual_kmong_";

export function kmongDbPath(): string {
  return process.env.KMONG_COLLECTOR_DB || path.join(os.homedir(), ".kakaocli", "kmong.db");
}

/** 수집기가 마지막으로 성공한 조회가 이보다 오래되면 고장으로 본다 (평소 5분마다 조회) */
const HEALTHY_MAX_AGE_SEC = 20 * 60;

/**
 * 크몽 수집기가 정상으로 돌고 있나 (첫 수집 완료 + 오류 없음 + 최근 20분 안에 조회 성공).
 * 정상이면 크몽 알림 묶음(제목 '크몽 새 메시지', 보낸 사람 없음)을 외부 목록에서 숨긴다.
 * 고장이면 다시 보여서 크몽 연락을 놓치지 않게 한다 (app/api/external)
 */
export function kmongCollectorHealthy(nowMs: number = Date.now()): boolean {
  const dbPath = kmongDbPath();
  if (!existsSync(dbPath)) return false;
  let db: Database.Database | null = null;
  try {
    db = new Database(dbPath, { readonly: true, fileMustExist: true, timeout: 1000 });
    const rows = db
      .prepare("SELECT key, value FROM meta WHERE key IN ('first_done', 'source_error', 'last_ok')")
      .all() as Array<{ key: string; value: string | null }>;
    const meta = new Map(rows.map((r) => [r.key, r.value ?? ""]));
    const lastOk = Number(meta.get("last_ok") ?? "0");
    return (
      meta.get("first_done") === "1" &&
      (meta.get("source_error") ?? "") === "" &&
      Number.isFinite(lastOk) &&
      nowMs / 1000 - lastOk <= HEALTHY_MAX_AGE_SEC
    );
  } catch {
    return false;
  } finally {
    db?.close();
  }
}

interface KmRow {
  seq: number;
  group_id: string;
  mid: number;
  partner: string | null;
  is_mine: number;
  text: string | null;
  files: string | null;
  action: string | null;
  at: string;
}

export function kmongChatId(groupId: string): string {
  return `${KMONG_CHAT_PREFIX}${groupId}`;
}

function toIso(value: string | number): string | null {
  const ms = typeof value === "number" ? value : Date.parse(value);
  if (!Number.isFinite(ms) || ms <= 0) return null;
  return new Date(ms).toISOString().replace(/\.\d{3}Z$/, "Z");
}

/** 본문 없는 크몽 시스템 메시지 종류 */
const ACTION_LABELS: Record<string, string> = {
  REQUEST: "견적 요청",
  RELATED_ORDER: "관련 주문",
  ORDER_TRACK_MESSAGE: "주문 진행 알림",
};

/** 본문 + 첨부 이름. 본문이 없는 견적 요청·주문 알림은 종류만 남긴다 */
function messageText(row: KmRow): string {
  let files: string[] = [];
  try {
    files = row.files ? (JSON.parse(row.files) as string[]) : [];
  } catch {
    files = [];
  }
  const parts = [row.text?.trim() || ""];
  for (const f of files) parts.push(`[파일] ${f}`);
  const text = parts.filter(Boolean).join("\n");
  if (text) return text;
  if (!row.action || row.action === "MESSAGE") return "";
  return `[${ACTION_LABELS[row.action] ?? "크몽 알림"}]`;
}

function readRows(): { rows: KmRow[]; lastSeq: number } | null {
  const dbPath = kmongDbPath();
  if (!existsSync(dbPath)) return null;
  const db = new Database(dbPath, { readonly: true, fileMustExist: true, timeout: 1000 });
  try {
    if (!db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'km_messages'").get()) return null;
    const raw = parseInt(getSetting(CURSOR_KEY) ?? "0", 10);
    let cursor = Number.isFinite(raw) && raw > 0 ? raw : 0;
    const maxSeq = (db.prepare("SELECT COALESCE(MAX(seq), 0) AS m FROM km_messages").get() as { m: number }).m;
    // 수집기 DB 를 새로 만들면 번호가 처음부터 → 커서를 되돌린다 (중복은 메시지 ID 가 막는다)
    if (maxSeq < cursor) cursor = 0;
    const rows = db
      .prepare(
        `SELECT seq, group_id, mid, partner, is_mine, text, files, action, at
         FROM km_messages WHERE seq > ? ORDER BY seq LIMIT ?`,
      )
      .all(cursor, BATCH_SIZE) as KmRow[];
    return { rows, lastSeq: rows.length > 0 ? rows[rows.length - 1].seq : cursor };
  } finally {
    db.close();
  }
}

export interface KmongImportResult {
  imported: number;
  chats: number;
  pushed: number;
}

/** 한 번 가져온다. 워커 tick 마다 worker_enabled 와 무관하게 부른다 (알림만 worker_enabled 를 따른다) */
export async function importKmongMessages(
  now: Date = new Date(),
  opts: { pollIntervalMs?: number } = {},
): Promise<KmongImportResult> {
  const maxAgeMs = Math.max(DEFAULT_NOTIFY_MAX_AGE_MS, 2 * (opts.pollIntervalMs ?? 0));
  const result: KmongImportResult = { imported: 0, chats: 0, pushed: 0 };
  // 이미 있던 크몽 방도 처음 한 번 고객으로 (분류가 없는 방만)
  if (getSetting("kmong_default_client_done") !== "1") {
    const n = defaultKmongRoomsToClient();
    setSetting("kmong_default_client_done", "1");
    console.log(`[kmong] 기존 크몽 방 ${n}개를 고객으로 분류`);
  }
  const read = readRows();
  if (!read) return result;
  if (read.rows.length === 0) {
    if (String(read.lastSeq) !== (getSetting(CURSOR_KEY) ?? "0")) setSetting(CURSOR_KEY, String(read.lastSeq));
    return result;
  }

  const messages: Message[] = [];
  const rooms = new Map<string, { name: string; lastAt: string; incoming: Message[]; isNew: boolean }>();
  for (const row of read.rows) {
    const timestamp = toIso(row.at);
    if (!timestamp) continue;
    const chatId = kmongChatId(row.group_id);
    const message: Message = {
      id: `km_${row.group_id}_${row.mid}`,
      chat_id: chatId,
      text: messageText(row),
      sender_id: row.is_mine ? "me" : `km_${row.group_id}`,
      sender_name: row.is_mine ? undefined : row.partner || undefined,
      is_from_me: row.is_mine === 1,
      timestamp,
      type: "text",
    };
    messages.push(message);
    const room = rooms.get(chatId) ?? {
      name: row.partner || "",
      lastAt: timestamp,
      incoming: [],
      isNew: !hasManualChat(chatId),
    };
    if (timestamp > room.lastAt) room.lastAt = timestamp;
    if (row.partner) room.name = row.partner;
    if (!message.is_from_me) room.incoming.push(message);
    rooms.set(chatId, room);
  }

  upsertMessages(messages);
  for (const [chatId, room] of rooms) {
    upsertSmsChat(chatId, room.name, room.lastAt);
    if (room.isNew) {
      markSmsReadUntil(chatId, toIso(now.getTime() - maxAgeMs) ?? room.lastAt);
      setCategoryIfMissing(chatId, "client");
    }
  }
  setSetting(CURSOR_KEY, String(read.lastSeq));
  result.imported = messages.length;
  result.chats = rooms.size;

  // 고객으로 분류한 방의 최근 메시지만 알린다 (크몽 알림 묶음 알림과 별개. 이건 고객 방 알림) (카톡 고객방 알림과 같은 worker_enabled 조건)
  if (getSetting("worker_enabled") !== "1") return result;
  const categories = await getCategories();
  const baseUrl = getSetting("app_url") || "http://localhost:3032";
  for (const [chatId, room] of rooms) {
    if (categories[chatId] !== "client") continue;
    const fresh = room.incoming.filter((m) => now.getTime() - Date.parse(m.timestamp) <= maxAgeMs);
    if (fresh.length === 0) continue;
    noteClientIncoming(chatId, room.name || "");
    const last = fresh[fresh.length - 1];
    const sent = await sendPush({
      title: `크몽 · ${room.name || "(알 수 없음)"}`,
      message: fresh.length > 1 ? `${last.text} (외 ${fresh.length - 1}건)` : last.text,
      click: `${baseUrl}/?chat=${encodeURIComponent(chatId)}`,
      priority: "default",
    });
    if (sent) result.pushed += 1;
    else console.error("[kmong] 텔레그램 알림 실패");
  }
  return result;
}
