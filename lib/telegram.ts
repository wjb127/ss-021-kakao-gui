// 텔레그램 봇 푸시 알림 전송
// BotFather에서 봇 생성 → token 발급 → 봇과 1:1 대화 시작 → /api/telegram/init 등으로 chat_id 확인
// settings: telegram_bot_token, telegram_chat_id, telegram_enabled

import { getSetting } from "./store";

const API_BASE = process.env.TELEGRAM_API_BASE || "https://api.telegram.org";

interface PushOptions {
  title?: string;
  message: string;
  // 클릭 시 열릴 URL (inline keyboard 버튼으로 부착)
  click?: string;
  // 우선순위: ntfy 호환용. 텔레그램은 disable_notification 토글로 매핑
  priority?: "low" | "default" | "high" | "urgent";
  // 호환용. 텔레그램은 사용 안 함
  tags?: string[];
  // ntfy 로 대신 보낼 때 쓸 문구 (ntfy 토픽은 공개라 결과 내용을 빼고 싶을 때)
  fallbackMessage?: string;
}

interface TelegramReplyMarkup {
  inline_keyboard: { text: string; url: string }[][];
}

interface TelegramPayload {
  chat_id: string;
  text: string;
  parse_mode: "HTML";
  disable_notification?: boolean;
  reply_markup?: TelegramReplyMarkup;
}

export async function sendPush(opts: PushOptions): Promise<boolean> {
  const enabled = getSetting("telegram_enabled");
  if (enabled !== "1") return false;

  const token = getSetting("telegram_bot_token");
  const chatId = getSetting("telegram_chat_id");
  if (!token || !chatId) return false;

  const text = opts.title
    ? `<b>${escapeHtml(opts.title)}</b>\n${escapeHtml(opts.message)}`
    : escapeHtml(opts.message);

  const payload: TelegramPayload = {
    chat_id: chatId,
    text,
    parse_mode: "HTML",
    disable_notification: opts.priority === "low",
  };

  if (opts.click) {
    payload.reply_markup = {
      inline_keyboard: [[{ text: "인박스 열기", url: opts.click }]],
    };
  }

  // 재부팅 직후처럼 네트워크가 덜 올라온 때 한 번 실패하면 알림이 통째로 사라진다 → 한 번 더, 그래도 안 되면 ntfy 로 대신
  for (let attempt = 1; attempt <= 2; attempt++) {
    try {
      const res = await fetch(`${API_BASE}/bot${token}/sendMessage`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(8_000),
      });
      if (res.ok) return true;
      console.error("telegram 전송 실패:", res.status, (await res.text()).slice(0, 200));
      // 4xx(토큰·chat_id 잘못 등)는 다시 보내도 같다
      if (res.status < 500) break;
    } catch (err) {
      console.error(`telegram 에러 (${attempt}/2):`, err instanceof Error ? err.message : err);
    }
    if (attempt < 2) await new Promise((r) => setTimeout(r, 2_000));
  }
  return sendNtfyFallback(opts);
}

/** 텔레그램이 끝내 실패했을 때 ntfy 로 대신 보낸다. 토픽은 .env.local 의 NTFY_FALLBACK_TOPIC (없으면 안 보냄) */
async function sendNtfyFallback(opts: PushOptions): Promise<boolean> {
  const topic = process.env.NTFY_FALLBACK_TOPIC;
  if (!topic) return false;
  try {
    const res = await fetch(process.env.NTFY_BASE || "https://ntfy.sh", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      // 한글 제목을 헤더로 보내면 깨지거나 거부돼서 JSON 본문으로 보낸다
      body: JSON.stringify({
        topic,
        title: `${opts.title ?? "카카오 인박스"} (텔레그램 실패, 대신 보냄)`,
        message: opts.fallbackMessage ?? opts.message,
        click: opts.click,
        priority: opts.priority === "high" || opts.priority === "urgent" ? 4 : opts.priority === "low" ? 2 : 3,
      }),
      signal: AbortSignal.timeout(8_000),
    });
    if (!res.ok) console.error("ntfy 대신 보내기 실패:", res.status);
    return res.ok;
  } catch (err) {
    console.error("ntfy 대신 보내기 에러:", err instanceof Error ? err.message : err);
    return false;
  }
}

// HTML parse_mode에서 안전한 텍스트로 이스케이프
function escapeHtml(s: string): string {
  return s
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
}

// 봇 토큰으로 최근 업데이트 조회 → 첫 chat_id 추출 (셋업 헬퍼)
// 사용자가 BotFather에서 봇 만들고 봇과 /start 한 뒤 호출
export async function fetchChatIdFromUpdates(token: string): Promise<{
  ok: boolean;
  chatId?: string;
  error?: string;
}> {
  try {
    const res = await fetch(`${API_BASE}/bot${token}/getUpdates`);
    if (!res.ok) {
      return { ok: false, error: `getUpdates ${res.status}` };
    }
    const data = (await res.json()) as {
      ok: boolean;
      result: { message?: { chat?: { id: number } } }[];
    };
    if (!data.ok) return { ok: false, error: "API 응답 ok=false" };
    for (let i = data.result.length - 1; i >= 0; i--) {
      const id = data.result[i]?.message?.chat?.id;
      if (id) return { ok: true, chatId: String(id) };
    }
    return { ok: false, error: "업데이트 없음 — 봇과 /start 보낸 뒤 재시도" };
  } catch (e) {
    return { ok: false, error: String(e) };
  }
}
