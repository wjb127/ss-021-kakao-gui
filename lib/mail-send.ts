// 메일 방에서 답장 보내기 (SMTP)
// - 받는 사람·보내는 계정·제목·스레드 헤더는 서버가 저장된 메일 정보(mail_meta)에서만 정한다. 화면이 보낸 주소는 쓰지 않는다
// - 보내는 계정 = 그 메일을 받은 계정. 받는 사람 = Reply-To, 없으면 보낸 사람
// ★ 본문·주소는 로그에 찍지 않는다
import { randomUUID } from "node:crypto";
import nodemailer, { type Transporter } from "nodemailer";
import { ImapFlow } from "imapflow";
import { readOpSecret } from "./op-secret";
import { MAIL_ACCOUNTS, type MailAccount } from "./mail-import";
import { getDb } from "./db";
import {
  getMailMeta,
  upsertMailMeta,
  upsertMessages,
  upsertSmsChat,
  type MailMeta,
} from "./store";
import type { Message } from "./types";

const transports = new Map<string, Promise<Transporter>>();
/** 보내지 않고 원문만 만드는 용도 */
const builder = nodemailer.createTransport({ streamTransport: true, buffer: true });

/**
 * 지메일은 SMTP 로 보내면 보낸편지함에 저장되지만 네이버는 안 된다 → IMAP 으로 직접 넣는다.
 * 실패해도 발송은 이미 끝났으니 로그만 남긴다
 */
async function saveToSent(account: MailAccount, raw: Buffer): Promise<void> {
  if (account.key === "gmail") return;
  const [user, pass] = await Promise.all([
    readOpSecret(`${account.opItem}/username`),
    readOpSecret(`${account.opItem}/password`),
  ]);
  const client = new ImapFlow({ host: account.host, port: 993, secure: true, auth: { user, pass }, logger: false });
  try {
    await client.connect();
    const sent = (await client.list()).find((b) => b.specialUse === "\\Sent");
    if (sent) await client.append(sent.path, raw, ["\\Seen"]);
  } catch (e) {
    console.error(`[mail] ${account.label} 보낸편지함 저장 실패:`, e instanceof Error ? e.message.slice(0, 120) : "unknown");
  } finally {
    await client.logout().catch(() => undefined);
  }
}

async function fromAddress(account: MailAccount): Promise<string> {
  const user = await readOpSecret(`${account.opItem}/username`);
  return user.includes("@") ? user : `${user}@${account.domain}`;
}

/** 계정별 SMTP 연결. 처음 한 번은 로그인만 확인한다(verify) */
function transportFor(account: MailAccount): Promise<Transporter> {
  let p = transports.get(account.key);
  if (!p) {
    p = (async () => {
      const [user, pass] = await Promise.all([
        readOpSecret(`${account.opItem}/username`),
        readOpSecret(`${account.opItem}/password`),
      ]);
      const t = nodemailer.createTransport({
        host: account.smtpHost,
        port: 465,
        secure: true,
        auth: { user, pass },
      });
      await t.verify();
      return t;
    })();
    transports.set(account.key, p);
    p.catch(() => transports.delete(account.key));
  }
  return p;
}

/** 답장 대상: 지정한 메일, 없으면 그 방에서 마지막으로 받은 메일 */
export function resolveReplyTarget(
  chatId: string,
  replyToMessageId?: string,
): MailMeta | null {
  if (replyToMessageId) {
    const meta = getMailMeta(replyToMessageId);
    return meta && meta.chat_id === chatId ? meta : null;
  }
  const row = getDb()
    .prepare(
      `SELECT mm.message_id FROM mail_meta mm JOIN messages m ON m.id = mm.message_id
        WHERE mm.chat_id = ? AND m.is_from_me = 0 ORDER BY m.timestamp DESC LIMIT 1`,
    )
    .get(chatId) as { message_id: string } | undefined;
  return row ? getMailMeta(row.message_id) : null;
}

export interface ReplyPreview {
  messageId: string;
  account: string;
  accountLabel: string;
  from: string;
  to: string;
  subject: string;
}

function replySubject(subject: string): string {
  return /^re:/i.test(subject.trim())
    ? subject.trim()
    : `Re: ${subject.trim()}`;
}

/** 확인창에 보여 줄 보내는 계정·받는 사람·제목 */
export async function previewReply(
  chatId: string,
  replyToMessageId?: string,
): Promise<ReplyPreview | null> {
  const meta = resolveReplyTarget(chatId, replyToMessageId);
  if (!meta) return null;
  const account = MAIL_ACCOUNTS.find((a) => a.key === meta.account);
  if (!account) return null;
  return {
    messageId: meta.message_id,
    account: account.key,
    accountLabel: account.label,
    from: await fromAddress(account),
    to: meta.reply_to || meta.from_addr,
    subject: replySubject(meta.subject),
  };
}

function quoteOriginal(meta: MailMeta): string {
  const row = getDb()
    .prepare("SELECT text, timestamp FROM messages WHERE id = ?")
    .get(meta.message_id) as { text: string; timestamp: string } | undefined;
  if (!row) return "";
  const body = row.text.replace(/^\[[^\n]*\]\n\n?/, "");
  const when = new Date(row.timestamp).toLocaleString("ko-KR", {
    timeZone: "Asia/Seoul",
  });
  const who = meta.from_name
    ? `${meta.from_name} <${meta.from_addr}>`
    : meta.from_addr;
  return `\n\n${when}, ${who} 작성:\n${body
    .split("\n")
    .map((l) => `> ${l}`)
    .join("\n")}`;
}

export async function sendMailReply(opts: {
  chatId: string;
  replyToMessageId?: string;
  text: string;
}): Promise<
  { ok: true; message: Message } | { ok: false; error: string; status: number }
> {
  const meta = resolveReplyTarget(opts.chatId, opts.replyToMessageId);
  if (!meta)
    return { ok: false, error: "답장할 메일을 찾지 못했어요", status: 404 };
  const account = MAIL_ACCOUNTS.find((a) => a.key === meta.account);
  if (!account)
    return { ok: false, error: "보낼 메일 계정을 찾지 못했어요", status: 404 };
  const to = meta.reply_to || meta.from_addr;
  if (!to) return { ok: false, error: "받는 주소가 없어요", status: 400 };

  let transport: Transporter;
  try {
    transport = await transportFor(account);
  } catch (e) {
    const reason = e instanceof Error ? e.message.slice(0, 120) : "unknown";
    console.error(`[mail] ${account.label} 보내기 로그인 실패:`, reason);
    return {
      ok: false,
      error: `${account.label} 보내기 로그인 실패 (SMTP 설정 확인 필요)`,
      status: 502,
    };
  }

  const subject = replySubject(meta.subject);
  const references = [meta.refs, meta.rfc_message_id]
    .filter(Boolean)
    .join(" ")
    .trim();
  const from = await fromAddress(account);
  const messageId = `<${randomUUID()}@${from.split("@")[1] || account.domain}>`;
  let raw: Buffer;
  try {
    // 원문을 먼저 만들어 두고(같은 Message-ID) SMTP 로 보내고, 네이버는 보낸편지함에도 넣는다
    const built = await builder.sendMail({
      from,
      to,
      subject,
      messageId,
      text: `${opts.text}${quoteOriginal(meta)}`,
      ...(meta.rfc_message_id ? { inReplyTo: meta.rfc_message_id } : {}),
      ...(references ? { references } : {}),
    });
    raw = built.message as Buffer;
    await transport.sendMail({ envelope: { from, to: [to] }, raw });
  } catch (e) {
    const reason = e instanceof Error ? e.message.slice(0, 120) : "unknown";
    console.error(`[mail] ${account.label} 보내기 실패:`, reason);
    return {
      ok: false,
      error: `메일을 보내지 못했어요: ${reason}`,
      status: 502,
    };
  }

  await saveToSent(account, raw);

  const now = new Date().toISOString().replace(/\.\d{3}Z$/, "Z");
  const id = `mailsent_${account.key}_${Date.now()}`;
  const message: Message = {
    id,
    chat_id: opts.chatId,
    text: `[${subject}]\n\n${opts.text}`,
    sender_id: from.toLowerCase(),
    sender_name: "나",
    is_from_me: true,
    timestamp: now,
    type: "text",
  };
  upsertMessages([message]);
  upsertMailMeta([
    {
      message_id: id,
      chat_id: opts.chatId,
      account: account.key,
      subject,
      from_addr: from.toLowerCase(),
      from_name: "",
      reply_to: "",
      rfc_message_id: messageId,
      refs: references,
      html: null,
      html_truncated: 0,
    },
  ]);
  upsertSmsChat(opts.chatId, "", now);
  return { ok: true, message };
}
