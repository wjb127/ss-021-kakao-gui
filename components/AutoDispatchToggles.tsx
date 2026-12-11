"use client";
// 오른쪽 패널 '연동' 탭: 이 방의 고객 메시지 자동 처리 / 자동배포 / 응대문구만 토글
import { useCallback, useEffect, useState } from "react";

interface AutoStatus {
  waitSec: number;
  lastTickAt: string | null;
  running: boolean;
  session: "idle" | "busy" | "none";
  queue: { firstSeenAt: string; dueAt: string; attempts: number; spawnedAt: string | null; busyNoticed: boolean } | null;
  log: { at: string; outcome: string; label: string; detail: string }[];
}

interface AutoState {
  enabled: boolean;
  deploy: boolean;
  replyOnly?: boolean;
  master: boolean;
  projectPaths: string[];
  status?: AutoStatus;
  actionResult?: { ok: boolean; message: string };
}

const SESSION_LABEL = { idle: "쉬는 중", busy: "일하는 중", none: "없음" } as const;

function clock(iso: string): string {
  return new Date(iso).toLocaleString("ko-KR", { month: "numeric", day: "numeric", hour: "2-digit", minute: "2-digit", hour12: false });
}

function Switch({ on, disabled, onChange, label }: { on: boolean; disabled?: boolean; onChange: (v: boolean) => void; label: string }) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={on}
      aria-label={label}
      disabled={disabled}
      onClick={() => onChange(!on)}
      className={`relative h-5 w-9 shrink-0 rounded-full transition-colors disabled:opacity-40 ${on ? "bg-[#2959AA]" : "bg-[#D6D8DF]"}`}
    >
      <span className={`absolute top-0.5 h-4 w-4 rounded-full bg-white shadow transition-all ${on ? "left-[18px]" : "left-0.5"}`} />
    </button>
  );
}

export function AutoDispatchToggles({ chatId, roomName, readOnly }: { chatId: string; roomName?: string; readOnly: boolean }) {
  const [state, setState] = useState<AutoState | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const [now, setNow] = useState(() => Date.now());

  const load = useCallback(async () => {
    try {
      const r = await fetch(`/api/auto-dispatch?chatId=${encodeURIComponent(chatId)}`);
      if (!r.ok) throw new Error(`불러오기 실패 (${r.status})`);
      setState((await r.json()) as AutoState);
    } catch (e) {
      setError(e instanceof Error ? e.message : "불러오기 실패");
    }
  }, [chatId]);

  // 방이 바뀌면 부모가 key 로 새로 만든다. 상태는 10초마다 다시 읽고(대기열·세션 상태), 남은 시간은 1초마다 다시 그린다
  useEffect(() => {
    load();
    const poll = setInterval(load, 10_000);
    const tick = setInterval(() => setNow(Date.now()), 1000);
    return () => {
      clearInterval(poll);
      clearInterval(tick);
    };
  }, [load]);

  const update = useCallback(
    async (patch: { enabled?: boolean; deploy?: boolean; replyOnly?: boolean; action?: "run_now" | "cancel"; roomName?: string }) => {
      setBusy(true);
      setError("");
      try {
        const r = await fetch("/api/auto-dispatch", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ chatId, ...patch }),
        });
        if (!r.ok) throw new Error(`저장 실패 (${r.status})`);
        const next = (await r.json()) as AutoState;
        setState(next);
        if (next.actionResult) setNotice(next.actionResult.message);
      } catch (e) {
        setError(e instanceof Error ? e.message : "저장 실패");
      } finally {
        setBusy(false);
      }
    },
    [chatId],
  );

  const noProject = state ? state.projectPaths.length === 0 : false;
  const st = state?.status;
  const q = st?.queue;
  const leftSec = q ? Math.max(0, Math.ceil((Date.parse(q.dueAt) - now) / 1000)) : 0;
  const tickAgo = st?.lastTickAt ? Math.round((now - Date.parse(st.lastTickAt)) / 1000) : null;
  let queueText = "대기 없음";
  if (st?.running) queueText = "지금 세션에 넣는 중";
  else if (q && leftSec > 0) queueText = `${Math.floor(leftSec / 60)}분 ${String(leftSec % 60).padStart(2, "0")}초 뒤 처리`;
  else if (q?.spawnedAt) queueText = "새 세션 준비 기다리는 중";
  else if (q && st?.session === "busy") queueText = "세션 작업 끝나길 기다리는 중 (끝나면 후속까지 합쳐 넣음)";
  else if (q) queueText = "다음 확인 때 처리";
  return (
    <div className="rounded border border-[#E8E9EC] bg-white p-2 space-y-2">
      <div className="text-[10px] text-[#6B7280]">고객 메시지 자동 처리</div>
      <div className="flex items-center gap-2">
        <div className="flex-1 min-w-0">
          <div className="text-[11px] font-semibold text-[#1A1F36]">자동 처리</div>
          <div className="text-[10px] text-[#9CA3AF] leading-tight">새 메시지를 2분 모아 프로젝트 세션에 /st (없으면 새 세션 /km)</div>
        </div>
        <Switch
          label="자동 처리"
          on={!!state?.enabled}
          disabled={readOnly || busy || !state || (noProject && !state.enabled)}
          onChange={(v) => update({ enabled: v })}
        />
      </div>
      <div className="flex items-center gap-2">
        <div className="flex-1 min-w-0">
          <div className="text-[11px] font-semibold text-[#1A1F36]">자동배포</div>
          <div className="text-[10px] text-[#9CA3AF] leading-tight">끄면 빌드까지만 하고 배포는 세션에서 내가 승인</div>
        </div>
        <Switch
          label="자동배포"
          on={!!state?.deploy}
          disabled={readOnly || busy || !state?.enabled}
          onChange={(v) => update({ deploy: v })}
        />
      </div>
      <div className="flex items-center gap-2">
        <div className="flex-1 min-w-0">
          <div className="text-[11px] font-semibold text-[#1A1F36]">응대문구만</div>
          <div className="text-[10px] text-[#9CA3AF] leading-tight">구현·커밋·배포 없이 /kr 로 응대문구와 할 일만 (켜면 자동배포는 꺼짐)</div>
        </div>
        <Switch
          label="응대문구만"
          on={!!state?.replyOnly}
          disabled={readOnly || busy || !state?.enabled}
          onChange={(v) => update({ replyOnly: v })}
        />
      </div>
      {st && !noProject && (
        <div className="rounded bg-[#F5F6F8] p-1.5 space-y-1">
          <div className="flex items-center gap-1 text-[10px]">
            <span className={`h-1.5 w-1.5 rounded-full ${q ? "bg-orange-500" : "bg-green-500"}`} />
            <span className="flex-1 min-w-0 font-semibold text-[#1A1F36]">{queueText}</span>
          </div>
          <div className="text-[9px] text-[#6B7280]">
            세션 {SESSION_LABEL[st.session]} · 모으는 시간 {Math.round(st.waitSec / 60)}분 · 워커 확인 {tickAgo === null ? "기록 없음" : `${tickAgo}초 전`}
          </div>
          <div className="flex gap-1">
            <button
              type="button"
              disabled={readOnly || busy || noProject || st.running || !state.master}
              onClick={() => update({ action: "run_now", roomName })}
              className="text-[10px] px-2 py-0.5 rounded bg-[#2959AA] hover:bg-[#1D3F7A] text-white disabled:bg-[#9CA3AF]"
              title="2분 대기를 건너뛰고 지금 세션에 넣는다 (세션이 일하는 중이면 끝난 뒤 넣는다)"
            >
              지금 실행
            </button>
            <button
              type="button"
              disabled={readOnly || busy || !q || st.running}
              onClick={() => update({ action: "cancel" })}
              className="text-[10px] px-2 py-0.5 rounded bg-[#E8E9EC] hover:bg-red-100 hover:text-red-600 text-[#1A1F36] disabled:opacity-40"
            >
              대기 취소
            </button>
          </div>
          {notice && <div className="text-[9px] text-[#2959AA]">{notice}</div>}
          {st.log.length > 0 && (
            <ul className="space-y-0.5 pt-0.5 border-t border-[#E8E9EC]">
              {st.log.map((l) => (
                <li key={l.at} className="flex gap-1 text-[9px] text-[#6B7280]">
                  <span className="shrink-0 tabular-nums">{clock(l.at)}</span>
                  <span className={`truncate ${l.outcome.startsWith("sent_") ? "text-[#1A1F36]" : l.outcome === "already_replied" || l.outcome === "cancelled" ? "" : "text-orange-700"}`} title={l.detail}>
                    {l.label}
                  </span>
                </li>
              ))}
            </ul>
          )}
        </div>
      )}
      {noProject && <div className="text-[10px] text-orange-700">아래에서 프로젝트 경로를 먼저 연결해야 켤 수 있어요.</div>}
      {state && !state.master && state.enabled && (
        <div className="text-[10px] text-orange-700">설정의 전체 스위치가 꺼져 있어 지금은 동작하지 않아요.</div>
      )}
      {error && <div className="text-[10px] text-red-600">{error}</div>}
    </div>
  );
}
