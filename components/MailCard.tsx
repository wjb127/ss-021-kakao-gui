"use client";
// 메일 방 전용: 말풍선 대신 메일 카드 + 답장 입력창
import { useEffect, useState, type ReactNode } from "react";
import type { Message } from "@/lib/types";
import ChannelBadge from "./ChannelBadge";

export interface MailItem {
  messageId: string;
  account: string;
  subject: string;
  fromAddr: string;
  fromName: string;
  replyTo: string;
  hasHtml: boolean;
  htmlTruncated: boolean;
}

const ACCOUNT_LABEL: Record<string, string> = {
  gmail: "지메일",
  naver: "네이버",
};

/** 방의 메일 정보 목록. 메시지 수가 바뀌면 다시 받는다 */
export function useMailItems(
  chatId: string | undefined,
  version: number,
): Record<string, MailItem> {
  const [items, setItems] = useState<Record<string, MailItem>>({});
  useEffect(() => {
    if (!chatId?.startsWith("manual_mail_")) {
      setItems({});
      return;
    }
    let cancelled = false;
    fetch(`/api/mail?chatId=${encodeURIComponent(chatId)}`)
      .then((r) => (r.ok ? r.json() : { items: [] }))
      .then((d: { items: MailItem[] }) => {
        if (!cancelled)
          setItems(Object.fromEntries(d.items.map((i) => [i.messageId, i])));
      })
      .catch(() => undefined);
    return () => {
      cancelled = true;
    };
  }, [chatId, version]);
  return items;
}

/** "[제목]\n\n본문" → 제목·본문 */
export function splitMailText(text: string): { subject: string; body: string } {
  const m = text.match(/^\[([^\n]*)\]\n?\n?([\s\S]*)$/);
  return m ? { subject: m[1], body: m[2] } : { subject: "", body: text };
}

/** 인용된 지난 메일이 시작하는 줄 */
function quoteStart(lines: string[]): number {
  for (let i = 1; i < lines.length; i++) {
    const l = lines[i].trim();
    if (/^>/.test(l)) return i;
    if (
      /^(On .+wrote:|.+작성:|-----\s*Original Message\s*-----|-+\s*원본 메일\s*-+)$/i.test(
        l,
      )
    )
      return i;
  }
  return -1;
}

const URL_RE = /(https?:\/\/[^\s<>"')\]]+)/g;

function linkify(
  text: string,
  highlight: (t: string) => ReactNode,
): ReactNode[] {
  const parts = text.split(URL_RE);
  return parts.map((p, i) =>
    i % 2 === 1 ? (
      <a
        key={i}
        href={p}
        target="_blank"
        rel="noopener noreferrer"
        className="text-[#2959AA] underline break-all"
      >
        {p}
      </a>
    ) : (
      <span key={i}>{highlight(p)}</span>
    ),
  );
}

function formatWhen(iso: string): string {
  try {
    return new Date(iso).toLocaleString("ko-KR", {
      month: "numeric",
      day: "numeric",
      hour: "2-digit",
      minute: "2-digit",
      hour12: false,
    });
  } catch {
    return "";
  }
}

export function MailMessageCard({
  message,
  item,
  chatId,
  active,
  canReply,
  highlight,
  onReply,
}: {
  message: Message;
  item?: MailItem;
  chatId: string;
  active: boolean;
  canReply: boolean;
  highlight: (t: string) => ReactNode;
  onReply: (messageId: string) => void;
}) {
  const { subject, body } = splitMailText(message.text || "");
  const lines = body.split("\n");
  const found = quoteStart(lines);
  // 인용문 앞에 쓴 글이 없으면 접지 않고 그대로 보여 준다
  const qs = found > 0 && lines.slice(0, found).join("").trim() ? found : -1;
  const main = qs > 0 ? lines.slice(0, qs).join("\n").trimEnd() : body;
  const quoted = qs > 0 ? lines.slice(qs).join("\n") : "";
  const [showQuoted, setShowQuoted] = useState(false);
  const [showHtml, setShowHtml] = useState(false);
  const [images, setImages] = useState(false);
  const mine = message.is_from_me;
  const fromLabel = mine
    ? "나"
    : item?.fromName ||
      message.sender_name ||
      item?.fromAddr ||
      message.sender_id;
  const htmlSrc = `/api/mail?chatId=${encodeURIComponent(chatId)}&id=${encodeURIComponent(message.id)}${images ? "&images=1" : ""}`;

  return (
    <div
      className={`rounded-lg border bg-white shadow-sm ${mine ? "ml-10 border-[#C9D6EE] bg-[#F4F7FC]" : "mr-10 border-gray-200"} ${
        active
          ? "ring-2 ring-[#F2C94C] ring-offset-2 ring-offset-[#F5F6F8]"
          : ""
      }`}
    >
      <div className="border-b border-gray-100 px-4 pt-3 pb-2">
        <div className="text-[15px] font-semibold leading-snug text-[#1A1F36] break-words">
          {highlight(subject || item?.subject || "(제목 없음)")}
        </div>
        <div className="mt-1 flex flex-wrap items-center gap-x-2 gap-y-0.5 text-[11px] text-[#6B7280]">
          <ChannelBadge channel="mail" size={14} />
          <span className="font-medium text-[#374151]">{fromLabel}</span>
          {!mine && item?.fromAddr && item.fromName && (
            <span className="break-all">&lt;{item.fromAddr}&gt;</span>
          )}
          {item?.account && (
            <span className="rounded bg-[#EEF0F4] px-1.5 py-px">
              {ACCOUNT_LABEL[item.account] ?? item.account}
            </span>
          )}
          <span>{formatWhen(message.timestamp)}</span>
        </div>
      </div>
      <div className="px-4 py-3 text-sm leading-6 text-[#1A1F36] whitespace-pre-wrap break-words select-text cursor-text">
        {main ? (
          linkify(main, highlight)
        ) : (
          <span className="text-[#9CA3AF]">(본문 없음)</span>
        )}
        {quoted && (
          <div className="mt-2">
            <button
              type="button"
              onClick={() => setShowQuoted((v) => !v)}
              className="rounded bg-[#EEF0F4] px-2 py-0.5 text-[11px] text-[#6B7280] hover:bg-[#E2E5EA]"
            >
              {showQuoted ? "이전 메일 접기" : "··· 이전 메일 보기"}
            </button>
            {showQuoted && (
              <div className="mt-2 border-l-2 border-[#D6D8DF] pl-3 text-[13px] text-[#6B7280]">
                {linkify(quoted, highlight)}
              </div>
            )}
          </div>
        )}
      </div>
      {showHtml && item?.hasHtml && (
        <div className="border-t border-gray-100 px-3 py-2">
          <div className="mb-1.5 flex items-center gap-2 text-[11px] text-[#6B7280]">
            <span>
              원문 · 스크립트 차단{images ? "" : " · 외부 이미지 차단"}
            </span>
            {!images && (
              <button
                type="button"
                onClick={() => setImages(true)}
                className="rounded border border-[#D6D8DF] px-1.5 py-px hover:bg-[#F5F6F8]"
              >
                이미지 보기
              </button>
            )}
          </div>
          <div className="h-[520px] resize-y overflow-hidden rounded border border-[#E5E7EB]">
            <iframe
              key={htmlSrc}
              src={htmlSrc}
              title={`메일 원문: ${subject}`}
              sandbox="allow-popups allow-popups-to-escape-sandbox"
              referrerPolicy="no-referrer"
              className="h-full w-full bg-white"
            />
          </div>
        </div>
      )}
      <div className="flex items-center gap-2 border-t border-gray-100 px-4 py-2">
        {item?.hasHtml && (
          <button
            type="button"
            onClick={() => setShowHtml((v) => !v)}
            className="rounded border border-[#D6D8DF] px-2 py-1 text-[11px] text-[#374151] hover:bg-[#F5F6F8]"
          >
            {showHtml ? "원문 닫기" : "원문 보기"}
          </button>
        )}
        {item?.htmlTruncated && (
          <span className="text-[11px] text-[#9CA3AF]">
            원문이 너무 커서 저장하지 않음
          </span>
        )}
        <span className="flex-1" />
        {canReply && !mine && (
          <button
            type="button"
            onClick={() => onReply(message.id)}
            className="rounded bg-[#2959AA] px-2.5 py-1 text-[11px] text-white hover:bg-[#1D3F7A]"
          >
            답장
          </button>
        )}
      </div>
    </div>
  );
}

interface ReplyPreview {
  messageId: string;
  accountLabel: string;
  from: string;
  to: string;
  subject: string;
}

export function MailReplyBar({
  chatId,
  replyTo,
  version,
  onSent,
}: {
  chatId: string;
  replyTo: string | null;
  version: number;
  onSent: () => void;
}) {
  const [preview, setPreview] = useState<ReplyPreview | null>(null);
  const [previewError, setPreviewError] = useState("");
  const [text, setText] = useState("");
  const [confirming, setConfirming] = useState(false);
  const [sending, setSending] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    setText("");
    setConfirming(false);
    setError("");
  }, [chatId]);

  useEffect(() => {
    let cancelled = false;
    setPreviewError("");
    const q = `/api/mail?chatId=${encodeURIComponent(chatId)}&preview=1${replyTo ? `&replyTo=${encodeURIComponent(replyTo)}` : ""}`;
    fetch(q)
      .then(async (r) => {
        const d = await r.json();
        if (cancelled) return;
        if (!r.ok) {
          setPreview(null);
          setPreviewError(d.error || "답장 대상을 찾지 못했어요");
        } else setPreview(d as ReplyPreview);
      })
      .catch(
        () => !cancelled && setPreviewError("답장 대상을 불러오지 못했어요"),
      );
    return () => {
      cancelled = true;
    };
  }, [chatId, replyTo, version]);

  async function send() {
    if (!preview || !text.trim() || sending) return;
    setSending(true);
    setError("");
    try {
      const r = await fetch("/api/mail", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          chatId,
          action: "reply",
          text: text.trim(),
          replyToMessageId: preview.messageId,
          confirmed: true,
        }),
      });
      const d = await r.json();
      if (!r.ok) throw new Error(d.error || "보내지 못했어요");
      setText("");
      setConfirming(false);
      onSent();
    } catch (e) {
      setError(e instanceof Error ? e.message : "보내지 못했어요");
      setConfirming(false);
    } finally {
      setSending(false);
    }
  }

  return (
    <div className="border-t border-[#D6D8DF] bg-white px-3 py-2 shrink-0">
      <div className="mb-1 flex flex-wrap items-center gap-x-2 gap-y-0.5 text-[11px] text-[#6B7280]">
        <ChannelBadge channel="mail" size={14} />
        {preview ? (
          <>
            <span className="font-medium text-[#374151]">
              {preview.subject}
            </span>
            <span>
              {preview.from} → {preview.to}
            </span>
          </>
        ) : (
          <span>{previewError || "답장 대상 확인 중…"}</span>
        )}
      </div>
      {error && <div className="mb-1 text-[11px] text-red-500">{error}</div>}
      {confirming && preview ? (
        <div className="rounded border border-[#F2C94C] bg-[#FFF8D6] p-2 text-xs text-[#1A1F36]">
          <div className="mb-1 font-semibold">이 메일을 보낼까요?</div>
          <div>
            보내는 계정: {preview.accountLabel} ({preview.from})
          </div>
          <div>받는 사람: {preview.to}</div>
          <div className="mb-2">제목: {preview.subject}</div>
          <div className="mb-2 max-h-32 overflow-auto whitespace-pre-wrap rounded bg-white p-1.5">
            {text}
          </div>
          <div className="flex gap-2">
            <button
              type="button"
              disabled={sending}
              onClick={() => void send()}
              className="rounded bg-[#2959AA] px-3 py-1 text-white disabled:bg-[#9CA3AF]"
            >
              {sending ? "보내는 중…" : "보내기"}
            </button>
            <button
              type="button"
              disabled={sending}
              onClick={() => setConfirming(false)}
              className="rounded border border-[#D6D8DF] px-3 py-1"
            >
              취소
            </button>
          </div>
        </div>
      ) : (
        <div className="flex items-end gap-2">
          <textarea
            value={text}
            onChange={(e) => setText(e.target.value)}
            onKeyDown={(e) => {
              if (
                e.key === "Enter" &&
                (e.metaKey || e.ctrlKey) &&
                !e.nativeEvent.isComposing &&
                text.trim() &&
                preview
              ) {
                e.preventDefault();
                setConfirming(true);
              }
            }}
            placeholder="메일 답장 입력 (⌘↵ 보내기)"
            rows={3}
            disabled={!preview}
            className="flex-1 resize-y rounded bg-[#F5F6F8] px-2 py-1.5 text-sm text-[#1A1F36] placeholder-[#9CA3AF] focus:bg-white focus:outline focus:outline-[#2959AA]"
          />
          <button
            type="button"
            disabled={!preview || !text.trim()}
            onClick={() => setConfirming(true)}
            className="shrink-0 rounded bg-[#2959AA] px-3 py-1.5 text-xs text-white hover:bg-[#1D3F7A] disabled:bg-[#9CA3AF]"
          >
            보내기
          </button>
        </div>
      )}
    </div>
  );
}
