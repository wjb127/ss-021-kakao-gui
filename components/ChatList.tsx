"use client";
import { useIsAdmin } from "./TeamShell";

// 채팅 목록 사이드바
import { memo, useMemo, useEffect, useRef, useState } from "react";
import ChannelBadge from "./ChannelBadge";
import { CHANNELS, channelOf, type MessageChannel } from "@/lib/channel";
import type { Category, Chat } from "@/lib/types";
import { ViewSwitcher } from "./ViewSwitcher";

interface Props {
  chats: Chat[];
  selectedChatId: string | null;
  onSelect: (id: string) => void;
  filter: "all" | "client" | "casual";
  onFilterChange: (f: "all" | "client" | "casual") => void;
  onCategoryChange: (chatId: string, category: Category | null) => void;
  onRefresh: () => void;
  refreshing: boolean;
  collapsed: boolean;
  onToggleCollapse: () => void;
  onSwitchToBoard: () => void;
  onSwitchToCard: () => void;
  onOpenSettings: () => void;
  onNewChat: () => void;
  onDeleteChat: (chatId: string) => void;
}

// 카테고리 배지 스타일 — 10% 포인트 컬러 기반
/** 방 목록을 한 번에 그리는 행 수 */
const ROW_PAGE = 60;

const CATEGORY_STYLES: Record<Category, string> = {
  bot:    "bg-[#6B7280] text-white",
  client: "bg-[#2959AA] text-white",
  casual: "bg-[#16A34A] text-white",
};

const CATEGORY_LABELS: Record<Category, string> = {
  bot: "봇",
  client: "고객",
  casual: "잡담",
};

const OPTIONS: { value: Category | null; label: string; style: string }[] = [
  { value: null,     label: "— 없음", style: "text-[#6B7280] hover:bg-[#E8E9EC]" },
  { value: "client", label: "고객",   style: "text-[#2959AA] hover:bg-[#E8E9EC]" },
  { value: "casual", label: "잡담",   style: "text-[#16A34A] hover:bg-[#E8E9EC]" },
  { value: "bot",    label: "봇",     style: "text-[#6B7280] hover:bg-[#E8E9EC]" },
];

function CategoryDropdown({
  category,
  onSelect,
  onOpenChange,
}: {
  category: Category | null;
  onSelect: (c: Category | null) => void;
  onOpenChange?: (open: boolean) => void;
}) {
  const readOnly = !useIsAdmin();
  const [open, setOpenState] = useState(false);
  const ref = useRef<HTMLDivElement>(null);

  function setOpen(v: boolean | ((p: boolean) => boolean)) {
    setOpenState((prev) => {
      const next = typeof v === "function" ? v(prev) : v;
      onOpenChange?.(next);
      return next;
    });
  }

  useEffect(() => {
    if (!open) return;
    function handler(e: MouseEvent) {
      if (ref.current && !ref.current.contains(e.target as Node)) {
        setOpen(false);
      }
    }
    document.addEventListener("mousedown", handler);
    return () => document.removeEventListener("mousedown", handler);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open]);

  return (
    <div ref={ref} className="relative shrink-0">
      <button
        disabled={readOnly}
        onClick={(e) => { e.stopPropagation(); setOpen((v) => !v); }}
        className={`text-[10px] px-1.5 py-0.5 rounded font-medium transition-colors ${
          category
            ? CATEGORY_STYLES[category]
            : "bg-[#E8E9EC] text-[#6B7280] border border-[#D6D8DF] hover:border-[#9CA3AF]"
        }`}
      >
        {category ? CATEGORY_LABELS[category] : "—"}
      </button>

      {/* 드롭다운 메뉴 — 흰 배경, 라이트 보더 */}
      {open && (
        <div className="absolute left-0 top-full mt-0.5 z-50 bg-white border border-[#D6D8DF] rounded shadow-md py-0.5 min-w-[64px]">
          {OPTIONS.map((opt) => (
            <button
              key={String(opt.value)}
              onClick={(e) => {
                e.stopPropagation();
                onSelect(opt.value);
                setOpen(false);
              }}
              className={`w-full text-left text-[11px] px-3 py-1.5 ${opt.style} ${
                category === opt.value ? "font-bold" : ""
              }`}
            >
              {opt.label}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}

function formatTime(iso: string): string {
  try {
    const d = new Date(iso);
    if (!iso || Number.isNaN(d.getTime())) return "";
    const now = new Date();
    const sameDay =
      d.getFullYear() === now.getFullYear() &&
      d.getMonth() === now.getMonth() &&
      d.getDate() === now.getDate();
    if (sameDay) {
      return d.toLocaleTimeString("ko-KR", {
        hour: "2-digit",
        minute: "2-digit",
        hour12: false,
      });
    }
    return `${d.getMonth() + 1}/${d.getDate()}`;
  } catch {
    return "";
  }
}

// 카테고리 → 원형 색상 (접힌 상태용)
const CATEGORY_DOT: Record<Category, string> = {
  client: "bg-[#2959AA]",
  casual: "bg-[#16A34A]",
  bot:    "bg-[#6B7280]",
};

// 채팅 행 — 모바일 좌측 스와이프 시 빨간 삭제 버튼 노출 (manual_* 전용)
const ChatRow = memo(function ChatRow({
  chat,
  isSelected,
  onSelect,
  onCategoryChange,
  onDeleteChat,
}: {
  chat: Chat;
  isSelected: boolean;
  onSelect: (id: string) => void;
  onCategoryChange: (chatId: string, category: Category | null) => void;
  onDeleteChat: (chatId: string) => void;
}) {
  const isAdmin = useIsAdmin();
  const isManual = isAdmin && chat.id.startsWith("manual_");
  const [offset, setOffset] = useState(0);
  const [dragging, setDragging] = useState(false);
  const [catOpen, setCatOpen] = useState(false); // 카테고리 드롭다운 열림 상태 (z-index 보정용)
  const startX = useRef(0);
  const startY = useRef(0);
  const horizontal = useRef(false);
  const REVEAL = 80;

  function handleTouchStart(e: React.TouchEvent) {
    if (!isManual) return;
    startX.current = e.touches[0].clientX;
    startY.current = e.touches[0].clientY;
    horizontal.current = false;
    setDragging(true);
  }

  function handleTouchMove(e: React.TouchEvent) {
    if (!isManual || !dragging) return;
    const dx = e.touches[0].clientX - startX.current;
    const dy = e.touches[0].clientY - startY.current;
    // 첫 이동에서 가로 의도 판단 (세로 스크롤 방해 방지)
    if (!horizontal.current) {
      if (Math.abs(dx) > 6 && Math.abs(dx) > Math.abs(dy)) {
        horizontal.current = true;
      } else if (Math.abs(dy) > 6) {
        setDragging(false);
        return;
      } else {
        return;
      }
    }
    // 이미 열린 상태에서 추가 좌측 드래그/우측 닫기 보정
    const base = offset;
    const next = Math.max(-REVEAL, Math.min(0, base + dx));
    setOffset(next);
  }

  function handleTouchEnd() {
    if (!isManual) return;
    setDragging(false);
    if (!horizontal.current) return;
    setOffset((prev) => (prev < -REVEAL / 2 ? -REVEAL : 0));
  }

  // manual 전용 파스텔 배경 (peach 계열)
  const manualBg = isSelected
    ? "bg-[#FFE3C2] border-l-2 border-l-[#F59E0B]"
    : "bg-[#FFF4E5] hover:bg-[#FCE7C8]";
  const normalBg = isSelected
    ? "bg-[#E8ECF5] border-l-2 border-l-[#2959AA]"
    : "hover:bg-[#E0E2E8]";

  return (
    <div className={`relative border-b border-[#C8CAD1] ${catOpen ? "z-30" : ""}`}
      style={catOpen || isSelected ? undefined : { contentVisibility: "auto", containIntrinsicSize: "auto 60px" }}>
      {/* 좌측 스와이프 시 노출되는 삭제 버튼 (manual_* 전용) */}
      {isManual && (
        <button
          onClick={() => {
            onDeleteChat(chat.id);
            setOffset(0);
          }}
          className="absolute right-0 top-0 bottom-0 w-20 bg-red-500 hover:bg-red-600 text-white text-xs font-medium flex items-center justify-center"
          style={{ opacity: offset < -8 ? 1 : 0, pointerEvents: offset < -8 ? "auto" : "none" }}
          aria-label="대화 삭제"
        >
          삭제
        </button>
      )}
      <div
        role="button"
        tabIndex={0}
        onClick={() => {
          // 열려있으면 클릭으로 닫기 우선
          if (offset < 0) {
            setOffset(0);
            return;
          }
          onSelect(chat.id);
        }}
        onKeyDown={(e) => {
          if (e.key === "Enter" || e.key === " ") {
            e.preventDefault();
            onSelect(chat.id);
          }
        }}
        onTouchStart={handleTouchStart}
        onTouchMove={handleTouchMove}
        onTouchEnd={handleTouchEnd}
        style={{
          transform: `translateX(${offset}px)`,
          transition: dragging ? "none" : "transform 0.2s",
        }}
        className={`relative w-full text-left px-3 py-2 cursor-pointer min-w-0 ${
          isManual ? manualBg : normalBg
        }`}
      >
        <div className="flex items-center gap-2 mb-1 min-w-0">
          <CategoryDropdown
            category={chat.category}
            onSelect={(cat) => onCategoryChange(chat.id, cat)}
            onOpenChange={setCatOpen}
          />
          <ChannelBadge channel={channelOf(String(chat.id))} size={16} />
          <span className="text-sm text-[#1A1F36] truncate flex-1 min-w-0">
            {(!chat.display_name || chat.display_name === "(unknown)")
              ? `(멤버 ${chat.member_count}명)`
              : chat.display_name}
          </span>
          {chat.unread_count > 0 && (
            <span className="text-[10px] bg-red-500 text-white rounded-full px-1.5 py-0.5 shrink-0">
              {chat.unread_count > 999 ? "999+" : chat.unread_count}
            </span>
          )}
          {isManual && (
            <button
              data-admin-only
              onClick={(e) => { e.stopPropagation(); onDeleteChat(chat.id); }}
              className="hidden md:inline text-[10px] text-[#9CA3AF] hover:text-red-500 transition-colors shrink-0"
              title="대화 삭제"
            >
              ×
            </button>
          )}
        </div>
        <div className="flex items-center justify-between text-[10px] text-[#6B7280]">
          <span>👥 {chat.member_count}</span>
          <span>{formatTime(chat.last_message_at)}</span>
        </div>
      </div>
    </div>
  );
});

export function ChatList({
  chats,
  selectedChatId,
  onSelect,
  filter,
  onFilterChange,
  onCategoryChange,
  onRefresh,
  refreshing,
  collapsed,
  onToggleCollapse,
  onSwitchToBoard,
  onSwitchToCard,
  onOpenSettings,
  onNewChat,
  onDeleteChat,
}: Props) {
  // 채팅방 이름 검색 (컴포넌트 내부 상태 — 상위 페이지 영향 없음)
  const [query, setQuery] = useState("");
  const [queryInput, setQueryInput] = useState("");
  const queryInputRef = useRef<HTMLInputElement>(null);
  const composingRef = useRef(false);

  // 채널 드롭다운 (모든 채널·카카오톡·문자·외부. 텔레그램·메일은 연결 전)
  const [channel, setChannel] = useState<MessageChannel>("all");

  // 채널별 안 읽은 방 수 (지금 고른 전체·고객·잡담 안에서)
  const unreadByChannel = useMemo(() => {
    const counts = new Map<MessageChannel, number>();
    for (const c of chats) {
      if (filter !== "all" && c.category !== filter) continue;
      if (!(c.unread_count > 0)) continue;
      const ch = channelOf(String(c.id));
      counts.set(ch, (counts.get(ch) ?? 0) + 1);
      counts.set("all", (counts.get("all") ?? 0) + 1);
    }
    return counts;
  }, [chats, filter]);

  const filtered = useMemo(() => {
    const byCategory = chats.filter(
      (c) =>
        (filter === "all" || c.category === filter) &&
        (channel === "all" || channelOf(String(c.id)) === channel),
    );

    const q = query.trim().toLowerCase();
    const list = q
      ? byCategory.filter((c) =>
          (c.display_name || "").toLowerCase().includes(q),
        )
      : byCategory;

    return [...list].sort((a, b) =>
      (b.last_message_at ?? "").localeCompare(a.last_message_at ?? ""),
    );
  }, [chats, filter, query, channel]);

  // 방이 1,200개 넘는 '전체'를 한 번에 다 그리면 누를 때마다 멈칫한다 → 앞에서부터 ROW_PAGE 개만 그리고 내리면 더 그린다
  // 데이터는 이미 다 받아 둔 상태라 새로 불러오지 않는다. 탭·채널·검색이 바뀌면 다시 첫 묶음부터
  const listKey = `${filter}|${channel}|${query}`;
  const [rowLimit, setRowLimit] = useState<{ key: string; n: number }>({ key: listKey, n: ROW_PAGE });
  const selectedIndex = selectedChatId ? filtered.findIndex((c) => c.id === selectedChatId) : -1;
  const limit = Math.max(rowLimit.key === listKey ? rowLimit.n : ROW_PAGE, selectedIndex + 1);
  const shown = filtered.length > limit ? filtered.slice(0, limit) : filtered;
  const moreRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const el = moreRef.current;
    if (!el) return;
    const io = new IntersectionObserver((entries) => {
      if (entries.some((e) => e.isIntersecting)) setRowLimit({ key: listKey, n: limit + ROW_PAGE });
    }, { rootMargin: "600px 0px" });
    io.observe(el);
    return () => io.disconnect();
  }, [listKey, limit, shown.length]);

  // ── 접힌 상태 ──────────────────────────────────────────
  if (collapsed) {
    return (
      <div className="flex flex-col h-full w-full bg-[#D6D8DF] border-r border-[#D6D8DF] items-center">
        {/* 펼치기 버튼 */}
        <button
          onClick={onToggleCollapse}
          className="w-full py-3 flex justify-center text-[#6B7280] hover:text-[#1A1F36] hover:bg-[#C8CAD1] transition-colors"
          title="목록 펼치기"
        >
          <svg className="w-4 h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}>
            <path strokeLinecap="round" strokeLinejoin="round" d="M9 5l7 7-7 7" />
          </svg>
        </button>
        <div className="flex-1 overflow-y-auto w-full">
          {shown.map((c) => {
            const isSelected = selectedChatId === c.id;
            const isManual = c.id.startsWith("manual_");
            const cls = isManual
              ? isSelected ? "bg-[#FFE3C2]" : "bg-[#FFF4E5] hover:bg-[#FCE7C8]"
              : isSelected ? "bg-[#E8ECF5]" : "hover:bg-[#C8CAD1]";
            return (
              <button
                key={c.id}
                onClick={() => onSelect(c.id)}
                title={c.display_name || `멤버 ${c.member_count}명`}
                className={`w-full py-2 flex justify-center relative transition-colors ${cls}`}
              >
                {/* 카테고리 점 */}
                <span className={`w-2.5 h-2.5 rounded-full ${
                  c.category ? CATEGORY_DOT[c.category] : "bg-[#9CA3AF]"
                }`} />
                {/* 미읽음 */}
                {c.unread_count > 0 && (
                  <span className="absolute top-1 right-1 text-[8px] bg-red-500 text-white rounded-full w-3.5 h-3.5 flex items-center justify-center">
                    {c.unread_count > 9 ? "9+" : c.unread_count}
                  </span>
                )}
              </button>
            );
          })}
          {shown.length < filtered.length && <div ref={moreRef} className="h-8" aria-hidden="true" />}
        </div>
      </div>
    );
  }

  return (
    /* 사이드바: 60% 배경 #D6D8DF */
    <div className="flex flex-col h-full w-full min-w-0 bg-[#D6D8DF] border-r border-[#D6D8DF]">
      {/* 헤더 영역: 30% 흰 패널 */}
      <div className="p-3 border-b border-[#D6D8DF] bg-white">
        <div className="flex items-center justify-between mb-2">
          <h1 className="text-base md:text-sm font-bold text-[#1A1F36]">카카오톡 인박스</h1>
          <div className="flex items-center gap-0.5 md:gap-1.5">
            {/* 1. 새 대화 추가 */}
            <button
              data-admin-only
              onClick={onNewChat}
              className="p-2 md:p-0 text-[#6B7280] hover:text-[#1A1F36] transition-colors"
              title="새 대화 추가"
              aria-label="새 대화 추가"
            >
              <svg className="w-6 h-6 md:w-4 md:h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}>
                <path strokeLinecap="round" strokeLinejoin="round" d="M12 4v16m8-8H4" />
              </svg>
            </button>
            {/* 2. 뷰 전환 드롭다운 */}
            <ViewSwitcher
              current="inbox"
              onChange={(v) => {
                if (v === "card") onSwitchToCard();
                else if (v === "board") onSwitchToBoard();
              }}
            />
            {/* 3. 새로고침 */}
            <button
              onClick={onRefresh}
              disabled={refreshing}
              className="p-2 md:p-0 text-[#6B7280] hover:text-[#1A1F36] disabled:text-[#9CA3AF] transition-colors"
              title="채팅 목록 새로고침"
              aria-label="새로고침"
            >
              <svg
                className={`w-6 h-6 md:w-4 md:h-4 ${refreshing ? "animate-spin text-[#2959AA]" : ""}`}
                fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}
              >
                <path strokeLinecap="round" strokeLinejoin="round"
                  d="M4 4v5h.582m15.356 2A8.001 8.001 0 004.582 9m0 0H9m11 11v-5h-.581m0 0a8.003 8.003 0 01-15.357-2m15.357 2H15" />
              </svg>
            </button>
            {/* 4. 설정 */}
            <button
              data-admin-only
              onClick={onOpenSettings}
              className="p-2 md:p-0 text-[#6B7280] hover:text-[#1A1F36] transition-colors"
              title="설정"
              aria-label="설정"
            >
              <svg className="w-6 h-6 md:w-4 md:h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}>
                <path strokeLinecap="round" strokeLinejoin="round"
                  d="M10.325 4.317c.426-1.756 2.924-1.756 3.35 0a1.724 1.724 0 002.573 1.066c1.543-.94 3.31.826 2.37 2.37a1.724 1.724 0 001.065 2.572c1.756.426 1.756 2.924 0 3.35a1.724 1.724 0 00-1.066 2.573c.94 1.543-.826 3.31-2.37 2.37a1.724 1.724 0 00-2.572 1.065c-.426 1.756-2.924 1.756-3.35 0a1.724 1.724 0 00-2.573-1.066c-1.543.94-3.31-.826-2.37-2.37a1.724 1.724 0 00-1.065-2.572c-1.756-.426-1.756-2.924 0-3.35a1.724 1.724 0 001.066-2.573c-.94-1.543.826-3.31 2.37-2.37.996.608 2.296.07 2.572-1.065z" />
                <path strokeLinecap="round" strokeLinejoin="round" d="M15 12a3 3 0 11-6 0 3 3 0 016 0z" />
              </svg>
            </button>
            {/* 5. 접기 — 데스크탑 전용 보조 */}
            <button
              onClick={onToggleCollapse}
              className="hidden md:inline-flex p-2 md:p-0 text-[#6B7280] hover:text-[#1A1F36] transition-colors"
              title="목록 접기"
              aria-label="목록 접기"
            >
              <svg className="w-6 h-6 md:w-4 md:h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}>
                <path strokeLinecap="round" strokeLinejoin="round" d="M15 19l-7-7 7-7" />
              </svg>
            </button>
          </div>
        </div>
        {/* 필터 탭 */}
        <div className="flex gap-1 text-sm md:text-xs">
          {(["all", "client", "casual"] as const).map((f) => (
            <button
              key={f}
              onClick={() => onFilterChange(f)}
              className={`flex-1 py-2 md:py-1 rounded transition-colors ${
                filter === f
                  ? "bg-[#2959AA] text-white"
                  : "bg-[#E8E9EC] text-[#1A1F36] hover:bg-[#D6D8DF]"
              }`}
            >
              {f === "all" ? "전체" : f === "client" ? "고객" : "잡담"}
            </button>
          ))}
        </div>
        {/* 채널 드롭다운 */}
        <label className="mt-2 flex items-center gap-2 h-10 md:h-8 px-2 rounded border border-[#D6D8DF] bg-[#F7F8FA] focus-within:border-[#2959AA]">
          <ChannelBadge channel={channel} size={16} />
          <select
            value={channel}
            onChange={(e) => setChannel(e.target.value as MessageChannel)}
            aria-label="채널 고르기"
            className="flex-1 min-w-0 bg-transparent text-sm md:text-xs text-[#1A1F36] focus:outline-none cursor-pointer"
          >
            {CHANNELS.map((c) => {
              const n = unreadByChannel.get(c.value) ?? 0;
              return (
                <option key={c.value} value={c.value} disabled={!c.connected}>
                  {/* 모든 채널(안 고른 상태)은 닫혔을 때 '채널'로 보이게 */}
                  {!c.connected ? `${c.title} (연결 전)` : c.value === "all" ? (n > 0 ? `채널 (${n})` : "채널") : n > 0 ? `${c.title} (${n})` : c.title}
                </option>
              );
            })}
          </select>
          {(unreadByChannel.get(channel) ?? 0) > 0 && (
            <span className="text-[10px] bg-red-500 text-white rounded-full px-1.5 py-0.5 shrink-0">
              {unreadByChannel.get(channel)}
            </span>
          )}
        </label>
        {/* 이름 검색 */}
        <div className="relative mt-2">
          <input
            ref={queryInputRef}
            type="text"
            defaultValue=""
            onChange={(event) => {
              if (composingRef.current) return;
              setQueryInput(event.target.value);
              setQuery(event.target.value);
            }}
            onCompositionStart={() => { composingRef.current = true; }}
            onCompositionEnd={(event) => {
              composingRef.current = false;
              setQueryInput(event.currentTarget.value);
              setQuery(event.currentTarget.value);
            }}
            placeholder="채팅방 이름 검색"
            aria-label="채팅방 이름 검색"
            spellCheck={false}
            autoCorrect="off"
            className="w-full h-10 md:h-8 text-sm md:text-xs leading-none pl-8 pr-24 rounded border border-[#D6D8DF] bg-[#F7F8FA] text-[#1A1F36] placeholder:text-[#9AA0AE] focus:outline-none focus:border-[#2959AA]"
          />
          <svg
            className="absolute left-2 top-1/2 -translate-y-1/2 w-3.5 h-3.5 text-[#9AA0AE] pointer-events-none"
            fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}
          >
            <path strokeLinecap="round" strokeLinejoin="round" d="M21 21l-4.35-4.35M17 11a6 6 0 11-12 0 6 6 0 0112 0z" />
          </svg>
          {queryInput && (
            <button
              type="button"
              onClick={() => {
                if (queryInputRef.current) queryInputRef.current.value = "";
                setQueryInput("");
                setQuery("");
                queryInputRef.current?.focus();
              }}
              title="검색어 지우기"
              aria-label="검색어 지우기"
              className="absolute right-[70px] top-1/2 -translate-y-1/2 w-6 h-6 grid place-items-center text-[#6B7280] hover:text-[#1A1F36]"
            >
              ×
            </button>
          )}
          <a
            href={`/search${queryInput.trim() ? `?q=${encodeURIComponent(queryInput.trim())}` : ""}`}
            title="메시지 내용까지 검색"
            className="absolute right-1.5 top-1/2 -translate-y-1/2 text-[10px] px-1.5 py-0.5 rounded bg-[#E8E9EC] text-[#2959AA] hover:bg-[#D6D8DF] transition-colors"
          >
            대화검색
          </a>
        </div>
      </div>

      {/* 채팅 목록 */}
      <div className="flex-1 overflow-y-auto">
        {filtered.length === 0 ? (
          <div className="text-xs text-[#6B7280] p-4 text-center">
            채팅이 없습니다
          </div>
        ) : (
          shown.map((c) => (
            <ChatRow
              key={c.id}
              chat={c}
              isSelected={selectedChatId === c.id}
              onSelect={onSelect}
              onCategoryChange={onCategoryChange}
              onDeleteChat={onDeleteChat}
            />
          ))
        )}
        {shown.length < filtered.length && <div ref={moreRef} className="h-8" aria-hidden="true" />}
      </div>
    </div>
  );
}
