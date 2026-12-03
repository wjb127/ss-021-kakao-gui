import { withTeamApi } from "@/lib/team-auth";
import type { TeamUser } from "@/lib/team-types";
export const GET = withTeamApi(handleGET, "chat");
export const POST = withTeamApi(handlePOST, "chat");
// 메일 방 전용
//  GET ?chatId=            → 방의 메일 정보 목록 (제목·보낸 사람·원문 있는지)
//  GET ?chatId=&id=        → 원문 HTML (스크립트·외부 요청 차단). &images=1 이면 외부 이미지만 허용
//  GET ?chatId=&preview=1  → 답장 확인창에 띄울 보내는 계정·받는 사람·제목 (&replyTo=메시지ID)
//  POST { chatId, action: "reply", text, replyToMessageId?, confirmed } → SMTP 답장 (관리자 + send_enabled + confirmed)
import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { getMailMeta, getMailMetaForChat, getSetting } from "@/lib/store";
import { previewReply, sendMailReply } from "@/lib/mail-send";
import { MAIL_CHAT_PREFIX } from "@/lib/mail-import";

export const dynamic = "force-dynamic";

function policy(images: boolean): string {
  return [
    "default-src 'none'",
    "style-src 'unsafe-inline'",
    `img-src data:${images ? " https: http:" : ""}`,
    "font-src data:",
    "form-action 'none'",
  ].join("; ");
}

/** 메일 HTML 을 보여 줘도 되게 다듬는다. 실제 차단은 CSP·iframe sandbox·WKWebView 자바스크립트 끄기가 맡는다 */
function safeHtml(html: string, images: boolean): string {
  const cleaned = html
    .replace(/<script\b[\s\S]*?<\/script\s*>/gi, "")
    .replace(/<script\b[^>]*>/gi, "")
    .replace(
      /<meta\b[^>]*http-equiv\s*=\s*["']?\s*(refresh|content-security-policy)[^>]*>/gi,
      "",
    )
    .replace(/<base\b[^>]*>/gi, "");
  const head =
    `<meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="${policy(images)}">` +
    `<base target="_blank"><meta name="viewport" content="width=device-width, initial-scale=1">` +
    `<style>html,body{margin:0;padding:12px;background:#fff;color:#111;font-family:-apple-system,BlinkMacSystemFont,sans-serif;word-break:break-word}img{max-width:100%;height:auto}</style>`;
  return head + cleaned;
}

async function handleGET(req: NextRequest, user: TeamUser) {
  const params = req.nextUrl.searchParams;
  const chatId = params.get("chatId") || "";
  if (!chatId.startsWith(MAIL_CHAT_PREFIX)) {
    return NextResponse.json({ error: "메일 방이 아니에요" }, { status: 400 });
  }

  const id = params.get("id");
  if (id) {
    const meta = getMailMeta(id);
    if (!meta || meta.chat_id !== chatId) {
      return NextResponse.json(
        { error: "메일을 찾지 못했어요" },
        { status: 404 },
      );
    }
    if (!meta.html) {
      return NextResponse.json(
        {
          error: meta.html_truncated
            ? "원문이 너무 커서 저장하지 않았어요"
            : "원문 HTML 이 없는 메일이에요",
        },
        { status: 404 },
      );
    }
    const images = params.get("images") === "1";
    return new NextResponse(safeHtml(meta.html, images), {
      headers: {
        "Content-Type": "text/html; charset=utf-8",
        "Content-Security-Policy": `sandbox allow-popups allow-popups-to-escape-sandbox; ${policy(images)}`,
        "X-Content-Type-Options": "nosniff",
        "Referrer-Policy": "no-referrer",
      },
    });
  }

  if (params.get("preview") === "1") {
    if (user.role !== "admin")
      return NextResponse.json(
        { error: "관리자만 답장할 수 있어요" },
        { status: 403 },
      );
    const preview = await previewReply(
      chatId,
      params.get("replyTo") || undefined,
    );
    if (!preview)
      return NextResponse.json(
        { error: "답장할 메일을 찾지 못했어요" },
        { status: 404 },
      );
    return NextResponse.json(preview);
  }

  const items = getMailMetaForChat(chatId).map((m) => ({
    messageId: m.message_id,
    account: m.account,
    subject: m.subject,
    fromAddr: m.from_addr,
    fromName: m.from_name,
    replyTo: m.reply_to,
    hasHtml: !!m.has_html,
    htmlTruncated: !!m.html_truncated,
  }));
  return NextResponse.json({ items });
}

async function handlePOST(req: NextRequest, user: TeamUser) {
  if (user.role !== "admin")
    return NextResponse.json(
      { error: "관리자만 답장할 수 있어요" },
      { status: 403 },
    );
  const body = (await req.json()) as {
    chatId?: string;
    action?: string;
    text?: string;
    replyToMessageId?: string;
    confirmed?: boolean;
  };
  if (body.action !== "reply")
    return NextResponse.json({ error: "알 수 없는 요청" }, { status: 400 });
  if (!body.chatId?.startsWith(MAIL_CHAT_PREFIX)) {
    return NextResponse.json({ error: "메일 방이 아니에요" }, { status: 400 });
  }
  if (!body.text?.trim())
    return NextResponse.json(
      { error: "내용을 입력해 주세요" },
      { status: 400 },
    );
  if (body.confirmed !== true) {
    return NextResponse.json(
      { error: "confirmed=true 필요 (확인창에서 보낸 것만)" },
      { status: 400 },
    );
  }
  if (getSetting("send_enabled") !== "1") {
    return NextResponse.json(
      { error: "답변 전송이 꺼져 있어요. 설정에서 켜 주세요" },
      { status: 403 },
    );
  }
  const result = await sendMailReply({
    chatId: body.chatId,
    replyToMessageId: body.replyToMessageId || undefined,
    text: body.text.trim(),
  });
  if (!result.ok)
    return NextResponse.json(
      { error: result.error },
      { status: result.status },
    );
  return NextResponse.json({ ok: true, message: result.message });
}
