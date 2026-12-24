// 텔레그램 수집기 DB(~/.kakaocli/telegram.db) tg_messages → 인박스 텔레그램 대화방(manual_tg_*) 가져오기
// - 수집기(scripts/telegram-collector.py)가 허용한 대화만 쌓는다. 여기서는 읽기 전용으로만 연다
// - 대화 하나 = 대화방 하나. manual_ 접두사라 기존 수동 채팅 경로(캐시 조회, 카톡 발송 차단)를 그대로 탄다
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
  markSmsReadUntil,
  setSetting,
  upsertMessages,
  upsertSmsChat,
} from "./store";
import { sendPush } from "./telegram";
import { noteClientIncoming } from "./auto-dispatch";
import type { Message } from "./types";

const CURSOR_KEY = "telegram_import_cursor";
const BATCH_SIZE = 1000;
/** 이보다 오래된 메시지는 알리지 않는다 (첫 메우기·서버 재시작 때 알림 폭주 방지) */
const DEFAULT_NOTIFY_MAX_AGE_MS = 10 * 60 * 1000;
export const TG_CHAT_PREFIX = "manual_tg_";

export function telegramDbPath(): string {
  return process.env.TELEGRAM_COLLECTOR_DB || path.join(os.homedir(), ".kakaocli", "telegram.db");
}

interface TgRow {
  seq: number;
  chat_id: string;
  msg_id: number;
  chat_title: string | null;
  sender_id: string | null;
  sender_name: string | null;
  is_from_me: number;
  text: string | null;
  has_media: number;
  at: number;
  edited: number;
}

export function tgChatId(chatId: string): string {
  return `${TG_CHAT_PREFIX}${chatId}`;
}

function toIso(seconds: number): string | null {
  const ms = Number(seconds) * 1000;
  if (!Number.isFinite(ms) || ms <= 0) return null;
  return new Date(ms).toISOString().replace(/\.\d{3}Z$/, "Z");
}

function readRows(): { rows: TgRow[]; lastSeq: number } | null {
  const dbPath = telegramDbPath();
  if (!existsSync(dbPath)) return null;
  const db = new Database(dbPath, { readonly: true, fileMustExist: true, timeout: 1000 });
  try {
    if (!db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'tg_messages'").get()) return null;
    const raw = parseInt(getSetting(CURSOR_KEY) ?? "0", 10);
    let cursor = Number.isFinite(raw) && raw > 0 ? raw : 0;
    const maxSeq = (db.prepare("SELECT COALESCE(MAX(seq), 0) AS m FROM tg_messages").get() as { m: number }).m;
    // 수집기 DB 를 새로 만들면 번호가 처음부터 → 커서를 되돌린다 (중복은 메시지 ID 가 막는다)
    if (maxSeq < cursor) cursor = 0;
    const rows = db
      .prepare(
        `SELECT seq, chat_id, msg_id, chat_title, sender_id, sender_name, is_from_me, text, has_media, at, edited
         FROM tg_messages WHERE seq > ? ORDER BY seq LIMIT ?`,
      )
      .all(cursor, BATCH_SIZE) as TgRow[];
    return { rows, lastSeq: rows.length > 0 ? rows[rows.length - 1].seq : cursor };
  } finally {
    db.close();
  }
}

export interface TelegramImportResult {
  imported: number;
  chats: number;
  pushed: number;
}

/** 한 번 가져온다. 워커 tick 마다 worker_enabled 와 무관하게 부른다 (알림만 worker_enabled 를 따른다) */
export async function importTelegramMessages(
  now: Date = new Date(),
  opts: { pollIntervalMs?: number } = {},
): Promise<TelegramImportResult> {
  const maxAgeMs = Math.max(DEFAULT_NOTIFY_MAX_AGE_MS, 2 * (opts.pollIntervalMs ?? 0));
  const result: TelegramImportResult = { imported: 0, chats: 0, pushed: 0 };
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
    const chatId = tgChatId(row.chat_id);
    const text = row.text || (row.has_media ? "[사진·파일]" : "");
    const message: Message = {
      id: `tg_${row.chat_id}_${row.msg_id}`,
      chat_id: chatId,
      text,
      sender_id: row.is_from_me ? "me" : `tg_${row.sender_id || row.chat_id}`,
      sender_name: row.is_from_me ? undefined : row.sender_name || row.chat_title || undefined,
      is_from_me: row.is_from_me === 1,
      timestamp,
      type: "text",
      is_edited: row.edited === 1,
    };
    messages.push(message);
    const room = rooms.get(chatId) ?? {
      name: row.chat_title || "",
      lastAt: timestamp,
      incoming: [],
      isNew: !hasManualChat(chatId),
    };
    if (timestamp > room.lastAt) room.lastAt = timestamp;
    if (row.chat_title) room.name = row.chat_title;
    // 고친 메시지는 다시 알리지 않는다
    if (!message.is_from_me && row.edited !== 1) room.incoming.push(message);
    rooms.set(chatId, room);
  }

  upsertMessages(messages);
  for (const [chatId, room] of rooms) {
    upsertSmsChat(chatId, room.name, room.lastAt);
    if (room.isNew) markSmsReadUntil(chatId, toIso((now.getTime() - maxAgeMs) / 1000) ?? room.lastAt);
  }
  setSetting(CURSOR_KEY, String(read.lastSeq));
  result.imported = messages.length;
  result.chats = rooms.size;

  // 고객으로 분류한 방의 최근 메시지만 알린다 (카톡 고객방 알림과 같은 worker_enabled 조건)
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
      title: `텔레그램 · ${room.name || "(알 수 없음)"}`,
      message: fresh.length > 1 ? `${last.text} (외 ${fresh.length - 1}건)` : last.text,
      click: `${baseUrl}/?chat=${encodeURIComponent(chatId)}`,
      priority: "default",
    });
    if (sent) result.pushed += 1;
    else console.error("[telegram] 텔레그램 알림 실패");
  }
  return result;
}
