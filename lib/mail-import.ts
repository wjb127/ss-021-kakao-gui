// 지메일·네이버 메일(IMAP) → 인박스 메일 대화방(manual_mail_*) 가져오기
// - 계정 비밀번호는 1Password AI-Agents 금고의 앱 비밀번호를 op 로 꺼내 쓴다 (값은 메모리에만)
// - 보낸 사람 주소 하나 = 대화방 하나. manual_ 접두사라 캐시 조회·카톡 발송 차단 경로를 그대로 탄다
// - 지메일은 받은편지함의 '기본' 탭만 (IMAP 검색은 category:primary 를 못 알아들어서 나머지 탭을 빼는 식으로), 네이버는 받은메일함만. 첫 실행은 최근 3일치
// - 고객(client)으로 분류한 보낸 사람의 새 메일만 텔레그램으로 알린다
// ★ 메일 제목·본문·주소는 로그에 찍지 않는다
import { createHash } from "node:crypto";
import { ImapFlow } from "imapflow";
import { simpleParser } from "mailparser";
import { convert as htmlToText } from "html-to-text";
import { readOpSecret } from "./op-secret";
import {
  existingMessageIds,
  getCategories,
  getDbMessageIdsLike,
  getSetting,
  markSmsRead,
  mailRoomExists,
  markSmsReadUntil,
  replaceLocalSentByRfc,
  setSetting,
  upsertMailMeta,
  upsertMessages,
  upsertSmsChat,
  type MailMeta,
} from "./store";
import { sendPush } from "./telegram";
import { noteClientIncoming } from "./auto-dispatch";
import type { Message } from "./types";

export const MAIL_CHAT_PREFIX = "manual_mail_";
/** 메일 서버를 이 간격보다 자주 열지 않는다 */
const MIN_INTERVAL_MS = 60_000;
const BACKFILL_DAYS = 3;
const BATCH = 50;
/** 원문을 이만큼까지 받는다 (넘으면 HTML 이 잘릴 수 있어 원문 보기를 막는다) */
const SOURCE_MAX_BYTES = 4_000_000;
/** 저장하는 HTML 상한 */
const HTML_MAX_CHARS = 800_000;
/** 지메일만 한 번 더 넓게 채우는 기간 (첫 연결 3일치 밖의 지난 메일) */
const GMAIL_BACKFILL_DAYS = 45;
/** 보낸편지함 첫 연결 때 가져오는 기간 */
const SENT_BACKFILL_DAYS = 45;
const BODY_MAX_CHARS = 4000;
const NOTIFY_MAX_AGE_MS = 15 * 60 * 1000;

export interface MailAccount {
  key: string;
  label: string;
  host: string;
  smtpHost: string;
  /** 아이디에 @ 가 없을 때 붙일 도메인 */
  domain: string;
  /** 1Password 항목 (username·password 필드) */
  opItem: string;
  /** 지메일 검색어(X-GM-RAW). 없으면 받은편지함 전체 */
  gmailQuery?: string;
}

export const MAIL_ACCOUNTS: MailAccount[] = [
  {
    key: "gmail",
    label: "지메일",
    host: "imap.gmail.com",
    smtpHost: "smtp.gmail.com",
    domain: "gmail.com",
    opItem: "op://AI-Agents/ss-021 gmail imap",
    // IMAP 검색은 category:primary 를 못 알아들어서(0건) 나머지 탭을 빼는 식으로 기본 탭만 고른다
    gmailQuery:
      "-category:promotions -category:social -category:updates -category:forums",
  },
  {
    key: "naver",
    label: "네이버",
    host: "imap.naver.com",
    smtpHost: "smtp.naver.com",
    domain: "naver.com",
    opItem: "op://AI-Agents/ss-021 naver imap",
  },
];

let lastRunAt = 0;
let running = false;
/** 실패한 계정은 10분 쉬었다 다시 (1Password·로그인 실패를 1분마다 두드리지 않게) */
const ERROR_BACKOFF_MS = 10 * 60 * 1000;
const nextTryAt = new Map<string, number>();

export function mailChatId(address: string): string {
  const key = address.trim().toLowerCase();
  return `${MAIL_CHAT_PREFIX}${createHash("sha1").update(key).digest("hex").slice(0, 16)}`;
}

function toIso(date: Date): string {
  return date.toISOString().replace(/\.\d{3}Z$/, "Z");
}

function cursorKey(account: MailAccount) {
  return `mail_cursor_${account.key}`;
}

/** "uidValidity:마지막UID" */
function readCursor(
  account: MailAccount,
): { validity: string; uid: number } | null {
  const raw = getSetting(cursorKey(account));
  if (!raw) return null;
  const [validity, uid] = raw.split(":");
  const n = parseInt(uid ?? "", 10);
  return validity && Number.isFinite(n) ? { validity, uid: n } : null;
}

export interface MailImportResult {
  imported: number;
  pushed: number;
  errors: number;
}

type FetchedMail = {
  uid: number;
  envelope?: {
    from?: Array<{ address?: string; name?: string }>;
    to?: Array<{ address?: string; name?: string }>;
    subject?: string;
    date?: Date | string;
  };
  internalDate?: Date | string;
  source?: Buffer;
};

function firstAddress(v: unknown): string {
  const obj = v as { value?: Array<{ address?: string }> } | Array<{ value?: Array<{ address?: string }> }> | undefined;
  const list = Array.isArray(obj) ? obj.flatMap((o) => o.value ?? []) : (obj?.value ?? []);
  return (list.find((a) => a.address)?.address || "").trim().toLowerCase();
}

/** IMAP 로 받은 메일 1통 → 메시지 + 메일 정보 */
async function parseFetched(
  msg: FetchedMail,
  account: MailAccount,
  validity: string,
  now: Date,
  sent = false,
): Promise<{ message: Message; meta: MailMeta } | null> {
  const from = msg.envelope?.from?.[0];
  // 보낸 메일은 받는 사람 방에 내 메일로 넣는다
  const peer = sent ? msg.envelope?.to?.[0] : from;
  const address = (peer?.address || "").trim();
  if (!address) return null;
  let body = "";
  let html: string | null = null;
  let htmlTruncated = 0;
  let rfcId = "";
  let refs = "";
  let replyTo = "";
  if (msg.source) {
    const cut = msg.source.length >= SOURCE_MAX_BYTES;
    try {
      const parsed = await simpleParser(msg.source);
      let plain = parsed.text || "";
      // 텍스트 본문 없이 HTML 만 있는 메일은 HTML 에서 글자만 뽑는다
      if (!plain.trim() && typeof parsed.html === "string") {
        plain = htmlToText(parsed.html, {
          wordwrap: false,
          selectors: [
            { selector: "img", format: "skip" },
            { selector: "a", options: { ignoreHref: true } },
            { selector: "style", format: "skip" },
          ],
        });
      }
      body = plain.replace(/\r/g, "").replace(/\n{3,}/g, "\n\n").trim();
      rfcId = parsed.messageId || "";
      refs = Array.isArray(parsed.references) ? parsed.references.join(" ") : parsed.references || "";
      replyTo = firstAddress(parsed.replyTo);
      if (typeof parsed.html === "string" && parsed.html.trim()) {
        if (cut || parsed.html.length > HTML_MAX_CHARS) htmlTruncated = 1;
        else html = parsed.html;
      }
    } catch {
      body = "";
    }
  }
  if (body.length > BODY_MAX_CHARS) body = `${body.slice(0, BODY_MAX_CHARS)}\n…(이하 생략)`;
  const subject = (msg.envelope?.subject || "(제목 없음)").trim();
  const date = msg.internalDate
    ? new Date(msg.internalDate)
    : msg.envelope?.date
      ? new Date(msg.envelope.date)
      : now;
  const id = sent ? `mail_${account.key}_sent_${validity}_${msg.uid}` : `mail_${account.key}_${validity}_${msg.uid}`;
  const chatId = mailChatId(address);
  return {
    message: {
      id,
      chat_id: chatId,
      text: body ? `[${subject}]\n\n${body}` : `[${subject}]`,
      sender_id: sent ? (from?.address || "me").toLowerCase() : address.toLowerCase(),
      sender_name: sent ? "나" : from?.name || address,
      is_from_me: sent,
      timestamp: toIso(date),
      type: "text",
    },
    meta: {
      message_id: id,
      chat_id: chatId,
      account: account.key,
      subject,
      from_addr: (sent ? from?.address || "" : address).toLowerCase(),
      from_name: sent ? "" : from?.name || "",
      reply_to: replyTo,
      rfc_message_id: rfcId,
      refs,
      html,
      html_truncated: htmlTruncated,
    },
  };
}

async function openClient(account: MailAccount): Promise<ImapFlow> {
  const [user, pass] = await Promise.all([
    readOpSecret(`${account.opItem}/username`),
    readOpSecret(`${account.opItem}/password`),
  ]);
  const client = new ImapFlow({
    host: account.host,
    port: 993,
    secure: true,
    auth: { user, pass },
    logger: false,
    socketTimeout: 60_000,
  });
  await client.connect();
  return client;
}

async function fetchParsed(
  client: ImapFlow,
  uids: number[],
  account: MailAccount,
  validity: string,
  now: Date,
  sent = false,
): Promise<{ items: Array<{ message: Message; meta: MailMeta }>; maxUid: number }> {
  const items: Array<{ message: Message; meta: MailMeta }> = [];
  let maxUid = 0;
  if (uids.length === 0) return { items, maxUid };
  for await (const msg of client.fetch(
    uids,
    { uid: true, envelope: true, internalDate: true, source: { maxLength: SOURCE_MAX_BYTES } },
    { uid: true },
  )) {
    maxUid = Math.max(maxUid, msg.uid);
    const got = await parseFetched(msg as FetchedMail, account, validity, now, sent);
    if (got) items.push(got);
  }
  return { items, maxUid };
}

async function importAccount(
  account: MailAccount,
  now: Date,
): Promise<{ messages: Message[]; metas: MailMeta[]; firstRun: boolean }> {
  const client = await openClient(account);
  const messages: Message[] = [];
  const metas: MailMeta[] = [];
  let firstRun = false;
  try {
    const lock = await client.getMailboxLock("INBOX", { readOnly: true });
    try {
      const mailbox = client.mailbox;
      if (!mailbox) return { messages, metas, firstRun };
      const validity = String(mailbox.uidValidity);
      const cursor = readCursor(account);
      firstRun = !cursor || cursor.validity !== validity;
      const query: Record<string, unknown> = {};
      if (firstRun) {
        query.since = new Date(now.getTime() - BACKFILL_DAYS * 86_400_000);
      } else {
        query.uid = `${cursor!.uid + 1}:*`;
      }
      if (account.gmailQuery) query.gmraw = account.gmailQuery;
      const found = (await client.search(query, { uid: true })) || [];
      const lastUid = cursor && !firstRun ? cursor.uid : 0;
      const sorted = found.filter((uid) => uid > lastUid).sort((a, b) => a - b);
      // 첫 실행은 최신 BATCH 건만 (오래된 것부터 자르면 나머지가 다음 차례에 새 메일처럼 들어와 안 읽음이 쌓인다)
      const uids = firstRun ? sorted.slice(-BATCH) : sorted.slice(0, BATCH);
      const got = await fetchParsed(client, uids, account, validity, now);
      for (const it of got.items) {
        messages.push(it.message);
        metas.push(it.meta);
      }
      let maxUid = Math.max(lastUid, got.maxUid);
      // 새 메일이 없어도 첫 실행이면 지금 위치를 기억한다 (다음부터 새 메일만)
      if (firstRun && maxUid === 0)
        maxUid = Math.max(0, Number(mailbox.uidNext ?? 1) - 1);
      if (maxUid > 0 || firstRun)
        setSetting(cursorKey(account), `${validity}:${maxUid}`);
    } finally {
      lock.release();
    }
  } finally {
    await client.logout().catch(() => undefined);
  }
  return { messages, metas, firstRun };
}

/**
 * 보낸편지함 → 받는 사람 메일 방에 내 메일로 (카톡처럼 시간순으로 이어진다)
 * - 처음엔 최근 SENT_BACKFILL_DAYS 일치 전부, 그 뒤엔 커서(mail_cursor_<key>_sent) 다음 것만
 * - 방이 아직 없으면 메시지만 저장해 두고 방은 만들지 않는다 (상대가 메일을 보내 방이 생기면 그때 함께 보인다)
 * - 앱에서 보낸 답장(mailsent_*)과 Message-ID 가 같으면 그 임시 기록을 지우고 보낸편지함 것으로 바꾼다
 */
async function importSent(account: MailAccount, now: Date): Promise<number> {
  const client = await openClient(account);
  let added = 0;
  try {
    const sentBox = (await client.list()).find((b) => b.specialUse === "\\Sent");
    if (!sentBox) return 0;
    const lock = await client.getMailboxLock(sentBox.path, { readOnly: true });
    try {
      const mailbox = client.mailbox;
      if (!mailbox) return 0;
      const validity = String(mailbox.uidValidity);
      const key = `mail_cursor_${account.key}_sent`;
      const raw = getSetting(key);
      const [cv, cu] = (raw || "").split(":");
      const lastUid = raw && cv === validity ? parseInt(cu, 10) || 0 : 0;
      const firstRun = !raw || cv !== validity;
      const found =
        (await client.search(
          firstRun ? { since: new Date(now.getTime() - SENT_BACKFILL_DAYS * 86_400_000) } : { uid: `${lastUid + 1}:*` },
          { uid: true },
        )) || [];
      const uids = found.filter((u) => u > lastUid).sort((a, b) => a - b);
      let maxUid = lastUid;
      for (let i = 0; i < uids.length; i += BATCH) {
        const got = await fetchParsed(client, uids.slice(i, i + BATCH), account, validity, now, true);
        maxUid = Math.max(maxUid, got.maxUid);
        for (const it of got.items) {
          if (it.meta.rfc_message_id) replaceLocalSentByRfc(it.meta.rfc_message_id);
        }
        upsertMessages(got.items.map((it) => it.message));
        upsertMailMeta(got.items.map((it) => it.meta));
        for (const it of got.items) {
          if (mailRoomExists(it.message.chat_id)) upsertSmsChat(it.message.chat_id, "", it.message.timestamp);
        }
        added += got.items.length;
        if (!firstRun) break;
      }
      if (firstRun && maxUid === 0) maxUid = Math.max(0, Number(mailbox.uidNext ?? 1) - 1);
      setSetting(key, `${validity}:${maxUid}`);
    } finally {
      lock.release();
    }
  } finally {
    await client.logout().catch(() => undefined);
  }
  return added;
}

/**
 * 한 번만 도는 채우기 (계정별 mail_backfill_v2_<key>. v2 는 HTML 만 있는 메일의 본문 채우기):
 * - 이미 가져온 메일은 원문 HTML·답장 헤더만 다시 받아 채운다
 * - 지메일은 기본 탭의 지난 45일치 중 빠진 메일을 더 가져온다 (읽음 처리, 알림 없음)
 * 커서(mail_cursor_*)는 건드리지 않는다
 */
async function backfillAccount(account: MailAccount, now: Date): Promise<number> {
  const client = await openClient(account);
  let added = 0;
  try {
    const lock = await client.getMailboxLock("INBOX", { readOnly: true });
    try {
      const mailbox = client.mailbox;
      if (!mailbox) return 0;
      const validity = String(mailbox.uidValidity);
      const prefix = `mail_${account.key}_${validity}_`;
      const known = getDbMessageIdsLike(`${prefix}%`)
        .map((id) => parseInt(id.slice(prefix.length), 10))
        .filter(Number.isFinite);
      const wanted = new Set<number>(known);
      if (account.gmailQuery) {
        const since = new Date(now.getTime() - GMAIL_BACKFILL_DAYS * 86_400_000);
        for (const uid of (await client.search({ since, gmraw: account.gmailQuery }, { uid: true })) || []) wanted.add(uid);
      }
      const all = [...wanted].sort((a, b) => a - b);
      for (let i = 0; i < all.length; i += BATCH) {
        const got = await fetchParsed(client, all.slice(i, i + BATCH), account, validity, now);
        const exists = existingMessageIds(got.items.map((it) => it.message.id));
        const fresh = got.items.filter((it) => !exists.has(it.message.id)).map((it) => it.message);
        // 이미 있던 메일도 본문을 다시 쓴다 (HTML 만 있던 메일의 빈 본문 채우기)
        upsertMessages(got.items.map((it) => it.message));
        upsertMailMeta(got.items.map((it) => it.meta));
        const rooms = new Map<string, { name: string; lastAt: string }>();
        for (const m of fresh) {
          const r = rooms.get(m.chat_id) ?? { name: m.sender_name || m.sender_id, lastAt: m.timestamp };
          if (m.timestamp > r.lastAt) r.lastAt = m.timestamp;
          rooms.set(m.chat_id, r);
        }
        for (const [chatId, r] of rooms) {
          upsertSmsChat(chatId, r.name, r.lastAt);
          // 채워 넣은 지난 메일만 읽음으로 (그 뒤 새로 온 안 읽은 메일은 그대로)
          markSmsReadUntil(chatId, r.lastAt);
        }
        added += fresh.length;
      }
    } finally {
      lock.release();
    }
  } finally {
    await client.logout().catch(() => undefined);
  }
  return added;
}

/** 워커 tick 마다 부른다. 메일 서버는 1분에 한 번만 연다. 알림은 worker_enabled 를 따른다 */
export async function importMail(
  now: Date = new Date(),
): Promise<MailImportResult> {
  const result: MailImportResult = { imported: 0, pushed: 0, errors: 0 };
  if (running || now.getTime() - lastRunAt < MIN_INTERVAL_MS) return result;
  if (getSetting("mail_enabled") === "0") return result;
  running = true;
  lastRunAt = now.getTime();
  try {
    for (const account of MAIL_ACCOUNTS) {
      if ((nextTryAt.get(account.key) ?? 0) > now.getTime()) continue;
      let got: { messages: Message[]; metas: MailMeta[]; firstRun: boolean };
      try {
        const backfillKey = `mail_backfill_v2_${account.key}`;
        if (getSetting(backfillKey) !== "1") {
          const added = await backfillAccount(account, now);
          setSetting(backfillKey, "1");
          console.log(`[mail] ${account.label} 지난 메일 채움 ${added}건`);
        }
        got = await importAccount(account, now);
        const sentAdded = await importSent(account, now);
        if (sentAdded > 0) console.log(`[mail] ${account.label} 보낸 메일 ${sentAdded}건`);
        if (getSetting(`mail_error_${account.key}`))
          setSetting(`mail_error_${account.key}`, "");
      } catch (e) {
        result.errors += 1;
        nextTryAt.set(account.key, now.getTime() + ERROR_BACKOFF_MS);
        const reason = e instanceof Error ? e.message.slice(0, 120) : "unknown";
        // 같은 오류를 30초마다 찍지 않게 바뀔 때만 남긴다
        if (getSetting(`mail_error_${account.key}`) !== reason) {
          setSetting(`mail_error_${account.key}`, reason);
          console.error(
            `[mail] ${account.label} 가져오기 실패:`,
            reason.includes("op") ? "1Password 항목 확인 필요" : reason,
          );
        }
        continue;
      }
      if (got.messages.length === 0) continue;
      upsertMessages(got.messages);
      upsertMailMeta(got.metas);
      const rooms = new Map<
        string,
        { name: string; lastAt: string; items: Message[] }
      >();
      for (const m of got.messages) {
        const room = rooms.get(m.chat_id) ?? {
          name: m.sender_name || m.sender_id,
          lastAt: m.timestamp,
          items: [],
        };
        if (m.timestamp > room.lastAt) room.lastAt = m.timestamp;
        room.items.push(m);
        rooms.set(m.chat_id, room);
      }
      for (const [chatId, room] of rooms) {
        upsertSmsChat(chatId, room.name, room.lastAt);
        // 첫 실행에 채운 지난 메일은 읽은 것으로 둔다 (안 읽음 숫자가 쏟아지지 않게)
        if (got.firstRun) markSmsRead(chatId);
      }
      result.imported += got.messages.length;

      if (got.firstRun || getSetting("worker_enabled") !== "1") continue;
      const categories = await getCategories();
      const baseUrl = getSetting("app_url") || "http://localhost:3032";
      for (const [chatId, room] of rooms) {
        if (categories[chatId] !== "client") continue;
        const fresh = room.items.filter(
          (m) => now.getTime() - Date.parse(m.timestamp) <= NOTIFY_MAX_AGE_MS,
        );
        if (fresh.length === 0) continue;
        noteClientIncoming(chatId, room.name);
        const last = fresh[fresh.length - 1];
        const subject = last.text.split("\n")[0];
        const sent = await sendPush({
          title: `메일 · ${room.name}`,
          message:
            fresh.length > 1
              ? `${subject} (외 ${fresh.length - 1}건)`
              : subject,
          click: `${baseUrl}/?chat=${encodeURIComponent(chatId)}`,
          priority: "default",
        });
        if (sent) result.pushed += 1;
      }
    }
  } finally {
    running = false;
  }
  return result;
}
