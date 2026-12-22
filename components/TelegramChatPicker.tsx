"use client";
// 설정 > 텔레그램 수집 대화 고르기
// 체크한 대화만 수집기가 인박스로 가져온다. 봇·구독 채널은 목록에 없다 (수집기가 뺀다)
// 체크 즉시 저장 → 수집기가 1분 안에 반영. 처음 고른 대화는 최근 30일치를 가져온다

import { useEffect, useMemo, useState } from "react";

interface TgChat {
  id: string;
  title: string;
  kind: string;
  lastAt: string | null;
  allowed: boolean;
}

interface TgState {
  chats: TgChat[];
  collector: { running: boolean; error: string };
}

function ago(iso: string | null): string {
  if (!iso) return "";
  const d = new Date(iso);
  return `${d.getMonth() + 1}/${d.getDate()}`;
}

export function TelegramChatPicker() {
  const [state, setState] = useState<TgState | null>(null);
  const [query, setQuery] = useState("");
  const [error, setError] = useState("");
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    fetch("/api/telegram/chats")
      .then((r) => (r.ok ? r.json() : Promise.reject(new Error(String(r.status)))))
      .then((s: TgState) => setState(s))
      .catch(() => setError("대화 목록을 불러오지 못했어요."));
  }, []);

  const shown = useMemo(() => {
    if (!state) return [];
    const q = query.trim().toLowerCase();
    const list = q ? state.chats.filter((c) => c.title.toLowerCase().includes(q)) : state.chats;
    // 고른 대화를 위로
    return [...list.filter((c) => c.allowed), ...list.filter((c) => !c.allowed)];
  }, [state, query]);

  async function toggle(id: string) {
    if (!state || saving) return;
    const next = state.chats.map((c) => (c.id === id ? { ...c, allowed: !c.allowed } : c));
    setSaving(true);
    setError("");
    try {
      const r = await fetch("/api/telegram/chats", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ allow: next.filter((c) => c.allowed).map((c) => c.id) }),
      });
      if (!r.ok) throw new Error(String(r.status));
      setState({ ...state, chats: next });
    } catch {
      setError("저장하지 못했어요. 다시 눌러 주세요.");
    } finally {
      setSaving(false);
    }
  }

  const picked = state?.chats.filter((c) => c.allowed).length ?? 0;

  return (
    <div className="mt-2 pt-2 border-t border-[#E8E9EC]">
      <div className="flex items-center justify-between">
        <div className="text-xs text-[#1A1F36]">텔레그램 수집 대화 ({picked}개)</div>
        {state && (
          <span className={`text-[10px] ${state.collector.running ? "text-green-600" : "text-orange-600"}`}>
            {state.collector.running ? "수집기 동작 중" : state.collector.error === "unauthorized" ? "로그인 끊김 · 다시 로그인 필요" : "수집기 꺼짐"}
          </span>
        )}
      </div>
      <div className="text-[10px] text-[#9CA3AF] leading-tight mb-1">
        체크한 대화만 인박스로 가져와요. 봇·구독 채널은 빠져 있어요. 처음 고른 대화는 최근 30일치를 가져와요
      </div>
      <input
        value={query}
        onChange={(e) => setQuery(e.target.value)}
        placeholder="대화 이름 검색"
        className="w-full text-[10px] px-2 py-1.5 bg-white border border-[#D6D8DF] rounded mb-1"
      />
      {error && <div className="text-[10px] text-red-500 mb-1">{error}</div>}
      <div className="max-h-56 overflow-y-auto border border-[#E8E9EC] rounded bg-white">
        {!state && !error && <div className="text-[10px] text-[#9CA3AF] p-2">불러오는 중…</div>}
        {state && shown.length === 0 && (
          <div className="text-[10px] text-[#9CA3AF] p-2">
            {state.chats.length === 0 ? "아직 수집기가 대화 목록을 올리지 않았어요." : "검색 결과가 없어요."}
          </div>
        )}
        {shown.map((c) => (
          <label
            key={c.id}
            className="flex items-center gap-2 px-2 py-1.5 border-b border-[#F1F2F4] last:border-b-0 cursor-pointer hover:bg-[#F7F8FA]"
          >
            <input type="checkbox" checked={c.allowed} disabled={saving} onChange={() => toggle(c.id)} />
            <span className="min-w-0 flex-1 truncate text-[11px] text-[#1A1F36]">{c.title}</span>
            <span className="text-[10px] text-[#9CA3AF] shrink-0">
              {c.kind === "group" ? "그룹" : "1:1"} {ago(c.lastAt)}
            </span>
          </label>
        ))}
      </div>
    </div>
  );
}
