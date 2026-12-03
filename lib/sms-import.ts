// 수집기 DB(~/.kakaocli/collector.db) sms_messages → 인박스 문자 대화방(manual_sms_*) 가져오기
// - 수집기가 아이폰 문자 전달로 맥 메시지 앱에 들어온 SMS·RCS 를 30초마다 쌓는다. 여기서는 읽기 전용으로만 연다
// - 번호 하나 = 대화방 하나. manual_ 접두사라 기존 수동 채팅 경로(캐시 조회, 카톡 발송 차단)를 그대로 탄다
// - 고객(client)으로 분류한 번호의 새 문자만 텔레그램으로 알린다. AI 분석은 자동으로 돌리지 않는다
// ★ 문자 내용·번호는 로그에 찍지 않는다

import Database from "better-sqlite3";
import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import path from "node:path";
import { collectorDbPath } from "./external-import";
import {
  getCategories,
  getSetting,
  setSetting,
  upsertMessages,
  upsertSmsChat,
} from "./store";
import { sendPush } from "./telegram";
import { noteClientIncoming } from "./auto-dispatch";
import type { Message } from "./types";

const CURSOR_KEY = "sms_import_cursor";
const ATTACHMENT_CURSOR_KEY = "sms_attachment_cursor";
const BATCH_SIZE = 1000;
/** 이보다 오래된 문자는 알리지 않는다 (첫 가져오기 30일치·서버 재시작 때 알림 폭주 방지) */
const DEFAULT_NOTIFY_MAX_AGE_MS = 10 * 60 * 1000;
export const SMS_CHAT_PREFIX = "manual_sms_";

interface SmsRow {
  id: number;
  guid: string;
  service: string;
  chat_key: string;
  handle: string;
  name: string;
  text: string;
  is_from_me: number;
  has_attachment: number;
  at: number;
}

/** 숫자만 남기고 +82 는 0 으로 (수집기 ContactBook.normalize 와 같은 규칙) */
export function normalizeSmsKey(value: string): string {
  const digits = value.replace(/\D/g, "");
  if (digits.startsWith("82") && digits.length >= 11)
    return `0${digits.slice(2)}`;
  return digits;
}

/** 010-1234-5678 꼴로. 모르는 형식이면 그대로 */
export function formatPhone(value: string): string {
  const d = normalizeSmsKey(value);
  if (/^01\d{8,9}$/.test(d))
    return d.length === 10
      ? `${d.slice(0, 3)}-${d.slice(3, 6)}-${d.slice(6)}`
      : `${d.slice(0, 3)}-${d.slice(3, 7)}-${d.slice(7)}`;
  if (/^02\d{7,8}$/.test(d))
    return `02-${d.slice(2, d.length - 4)}-${d.slice(-4)}`;
  if (/^0\d{9,10}$/.test(d))
    return `${d.slice(0, 3)}-${d.slice(3, d.length - 4)}-${d.slice(-4)}`;
  return value;
}

/** 대화 식별자 → 대화방 ID. 1:1 은 번호, 단체 문자(chatNNN)는 글자만 남긴 식별자 */
export function smsChatId(chatKey: string): string {
  // 식별자 전체가 전화번호 꼴일 때만 숫자로 정규화한다. 기업 발신명·단체방(chatNNN)은 글자를 살린다
  const phoneLike = /^\+?[\d\s()-]+$/.test(chatKey);
  if (phoneLike && normalizeSmsKey(chatKey)) return `${SMS_CHAT_PREFIX}${normalizeSmsKey(chatKey)}`;
  // 영문·숫자만으로 된 식별자는 그대로, 한글 발신명·이메일처럼 글자가 지워지는 건 해시로 (서로 다른 발신자가 합쳐지지 않게)
  if (/^[\w-]{1,64}$/.test(chatKey)) return `${SMS_CHAT_PREFIX}${chatKey}`;
  return `${SMS_CHAT_PREFIX}h${createHash("sha1").update(chatKey).digest("hex").slice(0, 16)}`;
}

function readCursor(): number {
  const n = parseInt(getSetting(CURSOR_KEY) ?? "0", 10);
  return Number.isFinite(n) && n > 0 ? n : 0;
}

function toIso(seconds: number): string | null {
  const ms = Number(seconds) * 1000;
  if (!Number.isFinite(ms) || ms <= 0) return null;
  // 카톡 메시지와 같은 꼴 (밀리초 없음)
  return new Date(ms).toISOString().replace(/\.\d{3}Z$/, "Z");
}

function readRows(): { rows: SmsRow[]; lastId: number } | null {
  const dbPath = collectorDbPath();
  if (!existsSync(dbPath)) return null;
  const db = new Database(dbPath, {
    readonly: true,
    fileMustExist: true,
    timeout: 1000,
  });
  try {
    const hasTable = db
      .prepare(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'sms_messages'",
      )
      .get();
    if (!hasTable) return null; // 문자 수집이 없는 옛 수집기
    let cursor = readCursor();
    const maxId = (
      db
        .prepare("SELECT COALESCE(MAX(id), 0) AS m FROM sms_messages")
        .get() as { m: number }
    ).m;
    // 수집기 DB 를 새로 만들면 번호가 처음부터 → 커서를 되돌린다 (중복은 메시지 ID 가 막는다)
    if (maxId < cursor) cursor = 0;
    const rows = db
      .prepare(
        `SELECT id, guid, service, chat_key, handle, name, text, is_from_me, has_attachment, at
         FROM sms_messages WHERE id > ? ORDER BY id LIMIT ?`,
      )
      .all(cursor, BATCH_SIZE) as SmsRow[];
    return {
      rows,
      lastId: rows.length > 0 ? rows[rows.length - 1].id : cursor,
    };
  } finally {
    db.close();
  }
}

interface AttachmentRow {
  id: number;
  guid: string;
  files: string;
  chat_key: string | null;
  handle: string | null;
  name: string | null;
  text: string | null;
  is_from_me: number | null;
  at: number | null;
}

interface AttachmentFile {
  path: string;
  name: string;
  mime: string;
  size: number;
}

/** 수집기가 복사해 둔 문자 첨부(sms_attachments)를 사진·파일 메시지로 가져온다.
 *  본문 없는 첨부 문자는 같은 ID(sms_<guid>)의 "[사진·파일]" 자리표시를 사진 메시지로 바꾸고,
 *  본문이 있으면 sms_<guid>_att 로 따로 둔다. 여러 장이면 폴더 경로를 넣는다(카톡 여러 장 사진과 같은 꼴) */
function importAttachments(): number {
  const dbPath = collectorDbPath();
  if (!existsSync(dbPath)) return 0;
  const db = new Database(dbPath, { readonly: true, fileMustExist: true, timeout: 1000 });
  let rows: AttachmentRow[];
  try {
    if (!db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'sms_attachments'").get())
      return 0;
    const raw = parseInt(getSetting(ATTACHMENT_CURSOR_KEY) ?? "0", 10);
    let cursor = Number.isFinite(raw) && raw > 0 ? raw : 0;
    const maxId = (db.prepare("SELECT COALESCE(MAX(id), 0) AS m FROM sms_attachments").get() as { m: number }).m;
    if (maxId < cursor) cursor = 0;
    rows = db
      .prepare(
        `SELECT a.id, a.guid, a.files, s.chat_key, s.handle, s.name, s.text, s.is_from_me, s.at
         FROM sms_attachments a LEFT JOIN sms_messages s ON s.guid = a.guid
         WHERE a.id > ? ORDER BY a.id LIMIT ?`,
      )
      .all(cursor, BATCH_SIZE) as AttachmentRow[];
  } finally {
    db.close();
  }
  if (rows.length === 0) return 0;

  const messages: Message[] = [];
  for (const row of rows) {
    if (!row.chat_key || row.at == null) continue;
    let files: AttachmentFile[] = [];
    try {
      files = JSON.parse(row.files) as AttachmentFile[];
    } catch {
      files = [];
    }
    files = files.filter((f) => f && typeof f.path === "string" && existsSync(f.path));
    if (files.length === 0) continue;
    const timestamp = toIso(row.at);
    if (!timestamp) continue;
    const allImages = files.every((f) => (f.mime || "").startsWith("image/"));
    const type = allImages ? "photo" : files.length === 1 && (files[0].mime || "").startsWith("video/") ? "video" : "file";
    const number = row.handle || row.chat_key;
    const isFromMe = row.is_from_me === 1;
    messages.push({
      id: row.text ? `sms_${row.guid}_att` : `sms_${row.guid}`,
      chat_id: smsChatId(row.chat_key),
      text: type === "photo" ? (files.length > 1 ? `사진 ${files.length}장` : "사진") : type === "video" ? "동영상" : files[0].name,
      sender_id: isFromMe ? "me" : normalizeSmsKey(number) || number,
      sender_name: isFromMe ? undefined : row.name || formatPhone(number),
      is_from_me: isFromMe,
      timestamp,
      type,
      localFilePath: files.length === 1 ? files[0].path : path.dirname(files[0].path),
    });
  }
  if (messages.length > 0) upsertMessages(messages);
  setSetting(ATTACHMENT_CURSOR_KEY, String(rows[rows.length - 1].id));
  return messages.length;
}

export interface SmsImportResult {
  imported: number;
  chats: number;
  pushed: number;
  attachments: number;
}

/** 한 번 가져온다. 워커 tick 마다 worker_enabled 와 무관하게 부른다 (알림만 worker_enabled 를 따른다) */
async function importSmsText(
  now: Date = new Date(),
  opts: { pollIntervalMs?: number } = {},
): Promise<SmsImportResult> {
  // 폴링 주기가 길면(최대 600초) 그 2배까지 늘린다 (external-import 와 같은 규칙)
  const maxAgeMs = Math.max(DEFAULT_NOTIFY_MAX_AGE_MS, 2 * (opts.pollIntervalMs ?? 0));
  const result: SmsImportResult = { imported: 0, chats: 0, pushed: 0, attachments: 0 };
  const read = readRows();
  if (!read) return result;
  if (read.rows.length === 0) {
    if (String(read.lastId) !== (getSetting(CURSOR_KEY) ?? "0"))
      setSetting(CURSOR_KEY, String(read.lastId));
    return result;
  }

  const messages: Message[] = [];
  const rooms = new Map<
    string,
    { name: string; lastAt: string; incoming: Message[] }
  >();
  for (const row of read.rows) {
    const timestamp = toIso(row.at);
    if (!timestamp) continue;
    const chatId = smsChatId(row.chat_key);
    const number = row.handle || row.chat_key;
    const roomName = row.name || formatPhone(row.chat_key);
    const text = row.text || (row.has_attachment ? "[사진·파일]" : "");
    const message: Message = {
      id: `sms_${row.guid}`,
      chat_id: chatId,
      text,
      sender_id: row.is_from_me ? "me" : normalizeSmsKey(number) || number,
      sender_name: row.is_from_me ? undefined : row.name || formatPhone(number),
      is_from_me: row.is_from_me === 1,
      timestamp,
      type: "text",
    };
    messages.push(message);
    const room = rooms.get(chatId) ?? {
      name: roomName,
      lastAt: timestamp,
      incoming: [],
    };
    if (timestamp > room.lastAt) room.lastAt = timestamp;
    if (row.name) room.name = row.name;
    if (!message.is_from_me) room.incoming.push(message);
    rooms.set(chatId, room);
  }

  upsertMessages(messages);
  for (const [chatId, room] of rooms)
    upsertSmsChat(chatId, room.name, room.lastAt);
  setSetting(CURSOR_KEY, String(read.lastId));
  result.imported = messages.length;
  result.chats = rooms.size;

  // 고객으로 분류한 번호의 최근 문자만 알린다 (카톡 고객방 알림과 같은 worker_enabled 조건)
  if (getSetting("worker_enabled") !== "1") return result;
  const categories = await getCategories();
  const baseUrl = getSetting("app_url") || "http://localhost:3032";
  for (const [chatId, room] of rooms) {
    if (categories[chatId] !== "client") continue;
    const fresh = room.incoming.filter(
      (m) => now.getTime() - Date.parse(m.timestamp) <= maxAgeMs,
    );
    if (fresh.length === 0) continue;
    noteClientIncoming(chatId, room.name || "");
    const last = fresh[fresh.length - 1];
    const sent = await sendPush({
      title: `문자 · ${room.name || "(알 수 없음)"}`,
      message:
        fresh.length > 1
          ? `${last.text} (외 ${fresh.length - 1}건)`
          : last.text,
      click: `${baseUrl}/?chat=${encodeURIComponent(chatId)}`,
      priority: "default",
    });
    if (sent) result.pushed += 1;
    else console.error("[sms] 텔레그램 알림 실패");
  }
  return result;
}

/** 한 번 가져온다. 워커 tick 마다 worker_enabled 와 무관하게 부른다 (알림만 worker_enabled 를 따른다).
 *  첨부는 본문 다음에 가져온다 (같은 ID 의 자리표시 글이 사진 메시지를 덮어쓰지 않게) */
export async function importSmsMessages(
  now: Date = new Date(),
  opts: { pollIntervalMs?: number } = {},
): Promise<SmsImportResult> {
  const result = await importSmsText(now, opts);
  try {
    result.attachments = importAttachments();
  } catch (e) {
    console.error("[sms] 첨부 가져오기 실패:", e instanceof Error ? e.name : "unknown");
  }
  return result;
}
