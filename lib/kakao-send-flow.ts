// 카카오톡 발송 한 경로: /api/send-message 와 승인 대기열 보내기가 같은 검사·발송·동기화를 탄다.
// 안전장치: confirmed === true, manual_ 거절, send_enabled === "1", chatId 로 실제 방을 다시 확인
import { after } from "next/server";
import { getSetting, replaceCachedMessage, upsertMessages } from "./store";
import { sendKakaoMessage } from "./kakao-sender";
import { findSendTarget, listMessages } from "./kakaocli";
import type { Message } from "./types";

export type SendFlowResult =
  | { ok: true; message: Message; target: string }
  /** reachedHelper: 발송 헬퍼까지 갔는지 (true 면 실제로 나갔을 수 있다) */
  | { ok: false; status: number; error: string; reachedHelper: boolean };

export async function sendKakaoFlow(
  chatId: string,
  text: string,
  confirmed: boolean,
): Promise<SendFlowResult> {
  if (!chatId || !text?.trim()) {
    return {
      ok: false,
      status: 400,
      error: "chatId, text 필수",
      reachedHelper: false,
    };
  }
  if (!confirmed) {
    return {
      ok: false,
      status: 400,
      error: "confirmed=true 필요 (UI에서 사용자 확인 후 호출)",
      reachedHelper: false,
    };
  }
  if (chatId.startsWith("manual_")) {
    return {
      ok: false,
      status: 400,
      error: "외부에서 복원한 채팅은 카카오톡으로 발송할 수 없음",
      reachedHelper: false,
    };
  }
  if (getSetting("send_enabled") !== "1") {
    return {
      ok: false,
      status: 403,
      error: "자동발송 비활성. 설정에서 활성화 필요",
      reachedHelper: false,
    };
  }

  const targetChat = await findSendTarget(chatId);
  if (!targetChat) {
    return {
      ok: false,
      status: 404,
      error: "선택한 카카오톡 채팅방을 찾을 수 없음",
      reachedHelper: false,
    };
  }

  const result = await sendKakaoMessage(text, targetChat);
  if (!result.ok) {
    return {
      ok: false,
      status: 500,
      error: result.error ?? "카카오톡 발송 실패",
      reachedHelper: true,
    };
  }

  // 화면에는 즉시 반영하고 실제 카카오 메시지 ID 동기화는 응답 이후 처리한다.
  const now = new Date().toISOString();
  const msg: Message = {
    id: `sent_${chatId}_${Date.now()}`,
    chat_id: chatId,
    sender_id: "me",
    text,
    is_from_me: true,
    timestamp: now,
    type: "text",
  };
  upsertMessages([msg]);

  after(async () => {
    try {
      await new Promise((resolve) => setTimeout(resolve, 350));
      const recent = await listMessages(chatId, "1d", 100);
      const sentAt = new Date(now).getTime();
      const actualMessage = recent
        .filter(
          (message) =>
            message.is_from_me && message.text.trim() === text.trim(),
        )
        .map((message) => ({
          message,
          distance: Math.abs(new Date(message.timestamp).getTime() - sentAt),
        }))
        .filter(({ distance }) => distance < 60_000)
        .sort((a, b) => a.distance - b.distance)[0]?.message;
      if (actualMessage) replaceCachedMessage(msg.id, actualMessage);
    } catch (error) {
      console.error("발송 메시지 ID 동기화 실패:", error);
    }
  });

  return { ok: true, message: msg, target: targetChat.chatName };
}
