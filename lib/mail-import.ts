// 지메일·네이버 메일(IMAP) → 인박스 메일 대화방(manual_mail_*) 가져오기
// - 계정 비밀번호는 1Password AI-Agents 금고의 앱 비밀번호를 op 로 꺼내 쓴다 (값은 메모리에만)
// - 보낸 사람 주소 하나 = 대화방 하나. manual_ 접두사라 캐시 조회·카톡 발송 차단 경로를 그대로 탄다
// - 지메일은 받은편지함의 '기본' 탭만 (IMAP 검색은 category:primary 를 못 알아들어서 나머지 탭을 빼는 식으로), 네이버는 받은메일함만. 첫 실행은 최근 3일치
// - 고객(client)으로 분류한 보낸 사람의 새 메일만 텔레그램으로 알린다
// ★ 메일 제목·본문·주소는 로그에 찍지 않는다
import { createHash } from "node:crypto";
import { ImapFlow } from "imapflow";
import { simpleParser } from "mailparser";
import { readOpSecret } from "./op-secret";
import {
  getCategories,
  getSetting,
  markSmsRead,
  setSetting,
  upsertMessages,
  upsertSmsChat,
} from "./store";
import { sendPush } from "./telegram";
import type { Message } from "./types";

export const MAIL_CHAT_PREFIX = "manual_mail_";
/** 메일 서버를 이 간격보다 자주 열지 않는다 */
const MIN_INTERVAL_MS = 60_000;
const BACKFILL_DAYS = 3;
const BATCH = 50;
const SOURCE_MAX_BYTES = 400_000;
const BODY_MAX_CHARS = 4000;
const NOTIFY_MAX_AGE_MS = 15 * 60 * 1000;

interface MailAccount {
  key: string;
  label: string;
  host: string;
  /** 1Password 항목 (username·password 필드) */
  opItem: string;
  /** 지메일 검색어(X-GM-RAW). 없으면 받은편지함 전체 */
  gmailQuery?: string;
}

const ACCOUNTS: MailAccount[] = [
  {
    key: "gmail",
    label: "지메일",
    host: "imap.gmail.com",
    opItem: "op://AI-Agents/ss-021 gmail imap",
    // IMAP 검색은 category:primary 를 못 알아들어서(0건) 나머지 탭을 빼는 식으로 기본 탭만 고른다
    gmailQuery:
      "-category:promotions -category:social -category:updates -category:forums",
  },
  {
    key: "naver",
    label: "네이버",
    host: "imap.naver.com",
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

async function importAccount(
  account: MailAccount,
  now: Date,
): Promise<{ messages: Message[]; firstRun: boolean }> {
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
  const messages: Message[] = [];
  let firstRun = false;
  try {
    const lock = await client.getMailboxLock("INBOX", { readOnly: true });
    try {
      const mailbox = client.mailbox;
      if (!mailbox) return { messages, firstRun };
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
      let maxUid = lastUid;
      if (uids.length > 0) {
        for await (const msg of client.fetch(
          uids,
          {
            uid: true,
            envelope: true,
            internalDate: true,
            source: { maxLength: SOURCE_MAX_BYTES },
          },
          { uid: true },
        )) {
          maxUid = Math.max(maxUid, msg.uid);
          const from = msg.envelope?.from?.[0];
          const address = (from?.address || "").trim();
          if (!address) continue;
          let body = "";
          if (msg.source) {
            try {
              const parsed = await simpleParser(msg.source);
              body = (parsed.text || "")
                .replace(/\r/g, "")
                .replace(/\n{3,}/g, "\n\n")
                .trim();
            } catch {
              body = "";
            }
          }
          if (body.length > BODY_MAX_CHARS)
            body = `${body.slice(0, BODY_MAX_CHARS)}\n…(이하 생략)`;
          const subject = (msg.envelope?.subject || "(제목 없음)").trim();
          const date = msg.internalDate
            ? new Date(msg.internalDate)
            : msg.envelope?.date
              ? new Date(msg.envelope.date)
              : now;
          messages.push({
            id: `mail_${account.key}_${validity}_${msg.uid}`,
            chat_id: mailChatId(address),
            text: body ? `[${subject}]\n\n${body}` : `[${subject}]`,
            sender_id: address.toLowerCase(),
            sender_name: from?.name || address,
            is_from_me: false,
            timestamp: toIso(date),
            type: "text",
          });
        }
      }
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
  return { messages, firstRun };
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
    for (const account of ACCOUNTS) {
      if ((nextTryAt.get(account.key) ?? 0) > now.getTime()) continue;
      let got: { messages: Message[]; firstRun: boolean };
      try {
        got = await importAccount(account, now);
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
