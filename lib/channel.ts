// 연락이 들어온 채널. 목록·채팅 머리·입력창에 글자 아이콘으로 표시한다 (데스크 MessageChannel 과 같은 규칙)
export type MessageChannel = "all" | "kakao" | "sms" | "telegram" | "mail" | "kmong" | "external";

export const CHANNELS: Array<{
  value: MessageChannel;
  title: string;
  letter: string;
  bg: string;
  fg: string;
  /** 아직 수집을 안 붙인 채널은 고를 수 없다 */
  connected: boolean;
}> = [
  { value: "all", title: "모든 채널", letter: "全", bg: "#4B524C", fg: "#FFFFFF", connected: true },
  { value: "kakao", title: "카카오톡", letter: "K", bg: "#F2C500", fg: "#3A2E00", connected: true },
  { value: "sms", title: "문자", letter: "S", bg: "#34A853", fg: "#FFFFFF", connected: true },
  { value: "telegram", title: "텔레그램", letter: "T", bg: "#2AA3E0", fg: "#FFFFFF", connected: true },
  { value: "mail", title: "메일", letter: "@", bg: "#8A5CD6", fg: "#FFFFFF", connected: true },
  { value: "kmong", title: "크몽", letter: "M", bg: "#1D1F2B", fg: "#FFD400", connected: true },
  { value: "external", title: "외부", letter: "外", bg: "#E0703A", fg: "#FFFFFF", connected: true },
];

/** 방 ID → 채널. 문자 방 · 메일 방 · 텔레그램 방 · 크몽 방(수집한 manual_kmong_) · 붙여넣은 수동 대화(외부) · 그 밖은 카카오톡 */
export function channelOf(chatId: string): MessageChannel {
  if (chatId.startsWith("manual_sms_")) return "sms";
  if (chatId.startsWith("manual_mail_")) return "mail";
  if (chatId.startsWith("manual_tg_")) return "telegram";
  if (chatId.startsWith("manual_kmong_")) return "kmong";
  if (chatId.startsWith("manual_")) return "external";
  return "kakao";
}

export function channelMeta(channel: MessageChannel) {
  return CHANNELS.find((c) => c.value === channel) ?? CHANNELS[0];
}
