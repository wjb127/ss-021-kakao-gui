"use client";
// 오른쪽 패널 '연동' 탭: 이 방의 고객 메시지 자동 처리 / 자동배포 토글
import { useCallback, useEffect, useState } from "react";

interface AutoState {
  enabled: boolean;
  deploy: boolean;
  master: boolean;
  projectPaths: string[];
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

export function AutoDispatchToggles({ chatId, readOnly }: { chatId: string; readOnly: boolean }) {
  const [state, setState] = useState<AutoState | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    // 방이 바뀌면 부모가 key 로 새로 만든다 → 여기서 상태를 비울 필요 없음
    let alive = true;
    fetch(`/api/auto-dispatch?chatId=${encodeURIComponent(chatId)}`)
      .then((r) => (r.ok ? r.json() : Promise.reject(new Error(`불러오기 실패 (${r.status})`))))
      .then((d: AutoState) => alive && setState(d))
      .catch((e: Error) => alive && setError(e.message));
    return () => {
      alive = false;
    };
  }, [chatId]);

  const update = useCallback(
    async (patch: { enabled?: boolean; deploy?: boolean }) => {
      setBusy(true);
      setError("");
      try {
        const r = await fetch("/api/auto-dispatch", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ chatId, ...patch }),
        });
        if (!r.ok) throw new Error(`저장 실패 (${r.status})`);
        setState((await r.json()) as AutoState);
      } catch (e) {
        setError(e instanceof Error ? e.message : "저장 실패");
      } finally {
        setBusy(false);
      }
    },
    [chatId],
  );

  const noProject = state ? state.projectPaths.length === 0 : false;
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
      {noProject && <div className="text-[10px] text-orange-700">아래에서 프로젝트 경로를 먼저 연결해야 켤 수 있어요.</div>}
      {state && !state.master && state.enabled && (
        <div className="text-[10px] text-orange-700">설정의 전체 스위치가 꺼져 있어 지금은 동작하지 않아요.</div>
      )}
      {error && <div className="text-[10px] text-red-600">{error}</div>}
    </div>
  );
}
