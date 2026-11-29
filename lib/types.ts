// 카카오톡 데이터 타입 정의
export type Category = "bot" | "client" | "casual";

export interface Chat {
  id: string;
  display_name: string;
  member_count: number;
  unread_count: number;
  last_message_at: string;
  last_message_preview?: string;
  type?: string;
  category: Category | null;
  board?: import("./board-types").BoardState;
}

export interface MessageAttachment {
  url?: string;
  thumbnailUrl?: string;
  imageUrls?: string[];
  thumbnailUrls?: string[];
  w?: number;
  h?: number;
  wl?: number[];
  hl?: number[];
  thumbnailWidth?: number;
  thumbnailHeight?: number;
  thumbnailWidths?: number[];
  thumbnailHeights?: number[];
  s?: number;
  sl?: number[];
  mt?: string;
  mtl?: string[];
  name?: string;
}

export interface Message {
  id: string;
  chat_id: string;
  text: string;
  sender_id: string;
  sender_name?: string;
  is_from_me: boolean;
  timestamp: string;
  type: string;
  // 카카오 삭제 이벤트가 가리키는 원본 메시지 ID.
  deleted_message_id?: string;
  // 카카오 수정 이벤트가 가리키는 원본 메시지 ID. 캐시 정리에 사용한다.
  edited_message_id?: string;
  is_edited?: boolean;
  // 삭제 여부만 표시하고 원문과 첨부 데이터는 로컬 캐시에 계속 보존한다.
  is_deleted?: boolean;
  deleted_at?: string;
  reply?: {
    messageId: string;
    senderId: string;
    senderName?: string;
    text: string;
    type: number;
  };
  // 카톡 앱에서 다운받은 로컬 파일 경로 (사진/동영상/파일에만 있음)
  localFilePath?: string;
  // 첨부 메타데이터 (썸네일/원본 URL 등). manual 채팅엔 없음
  attachment?: MessageAttachment;
}

export interface MessageCursor {
  timestamp: string;
  id: string;
}

export interface MessagePage {
  messages: Message[];
  hasMore: boolean;
  nextCursor: MessageCursor | null;
  total: number;
  deletedMessageIds?: string[];
  historyPending?: boolean;
  syncPending?: boolean;
  syncFailed?: boolean;
}

export type Urgency = "Low" | "Medium" | "High" | "Critical";

export interface Analysis {
  summary: string;
  urgency: Urgency;
  todos: string[];
  nextAction: string;
  analyzedAt: string;
}

// ─── 고객 요청 (카톡 자동 추출) ───────────────────────────────────────────────

export type RequestKind =
  | "fix"      // 수정 요청
  | "feature"  // 신규 기능/추가
  | "asset"    // 자료·파일 전달/요청
  | "question" // 질문 (답변 필요)
  | "payment"  // 입금/정산 관련
  | "info";    // 단순 공지·정보

export type RequestStatus = "open" | "in_progress" | "done" | "dismissed";

export interface ClientRequest {
  id: string;
  chatId: string;
  sourceMsgId: string | null;
  title: string;
  detail: string;
  kind: RequestKind;
  status: RequestStatus;
  projectPath: string | null;
  confidence: number | null;
  runId: string | null;
  createdAt: string;
  updatedAt: string;
}

export interface CategoriesFile {
  [chatId: string]: Category;
}

export interface TodosFile {
  [chatId: string]: Analysis;
}

// ─── 외부 알림 (macOS 알림 DB 수집기 → 크몽·숨고·카톡) ──────────────────────

export type ExternalChannel = "kmong" | "soomgo" | "kakao";

export type ExternalThreadStatus = "open" | "done";

/** 같은 대화로 보이는 외부 알림 묶음. 시각은 모두 ISO 문자열(UTC) */
export interface ExternalThread {
  id: number;
  /** 묶음 키. 카톡은 `kakao:<chatId>`, 크몽·숨고는 채널 이름 */
  threadKey: string;
  channel: ExternalChannel;
  /** 카톡 방 번호. 크몽·숨고는 대화 식별자가 없어 null */
  chatId: string | null;
  title: string;
  /** 레이더 wants_draft 와 같은 판정. 광고·공지성 알림은 false */
  actionable: boolean;
  status: ExternalThreadStatus;
  firstAt: string;
  lastAt: string;
  doneAt: string | null;
  notified: boolean;
  messageCount: number;
  /** 마지막 메시지 본문 (목록 표시용) */
  preview: string;
}

export interface ExternalMessage {
  id: number;
  threadId: number;
  /** macOS 알림 DB 의 rec_id */
  recId: number;
  body: string;
  at: string;
}
