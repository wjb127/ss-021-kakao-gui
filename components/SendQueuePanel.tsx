"use client";
// 보낼 문구 승인 대기열 (관리자만). AI 가 /kakao-inbox send 로 올린 문구를 여기서 보내기·고치기·버리기 한다.
// 보내기는 확인 단계를 한 번 더 거친다. 서버는 화면에 보인 원문(해시)과 대조한 뒤에만 보낸다.
import { useCallback, useEffect, useState } from "react";
import { useIsAdmin } from "./TeamShell";

interface QueueItem {
  id: number;
  chatId: string;
  roomName: string;
  text: string;
  textHash: string;
  source: string;
  status: "pending" | "sending" | "failed";
  createdAt: string;
  error: string | null;
}

interface QueueResponse {
  open: QueueItem[];
  sendEnabled: boolean;
}

const STATUS_LABEL: Record<QueueItem["status"], string> = {
  pending: "승인 대기",
  sending: "보내는 중 (결과 모름)",
  failed: "실패 (결과 모름)",
};

export function SendQueuePanel() {
  const isAdmin = useIsAdmin();
  const [data, setData] = useState<QueueResponse | null>(null);
  const [open, setOpen] = useState(false);
  const [drafts, setDrafts] = useState<Record<number, string>>({});
  const [confirmId, setConfirmId] = useState<number | null>(null);
  const [busyId, setBusyId] = useState<number | null>(null);
  const [notice, setNotice] = useState<string>("");

  const load = useCallback(async () => {
    try {
      const res = await fetch("/api/send-queue", { cache: "no-store" });
      if (!res.ok) return;
      setData((await res.json()) as QueueResponse);
    } catch {
      /* 다음 주기에 다시 */
    }
  }, []);

  useEffect(() => {
    if (!isAdmin) return;
    const first = window.setTimeout(load, 0);
    const timer = window.setInterval(load, 10_000);
    return () => {
      window.clearTimeout(first);
      window.clearInterval(timer);
    };
  }, [isAdmin, load]);

  if (!isAdmin || !data || data.open.length === 0) return null;
  const items = data.open;
  const pending = items.filter((x) => x.status === "pending").length;

  async function act(item: QueueItem, action: "send" | "discard") {
    setBusyId(item.id);
    setNotice("");
    try {
      const text = drafts[item.id] ?? item.text;
      const res = await fetch("/api/send-queue", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(
          action === "send"
            ? {
                action,
                id: item.id,
                shownHash: item.textHash,
                text,
                confirmed: true,
              }
            : { action, id: item.id },
        ),
      });
      const body = (await res.json()) as { error?: string; target?: string };
      if (!res.ok) throw new Error(body.error || "처리하지 못했어요");
      setNotice(
        action === "send"
          ? `「${body.target ?? item.roomName}」에 보냈어요`
          : "버렸어요",
      );
      setDrafts((d) => {
        const next = { ...d };
        delete next[item.id];
        return next;
      });
    } catch (e) {
      setNotice(e instanceof Error ? e.message : "처리하지 못했어요");
    } finally {
      setBusyId(null);
      setConfirmId(null);
      void load();
    }
  }

  return (
    <>
      <button
        onClick={() => setOpen(true)}
        className="fixed bottom-3 right-3 z-40 rounded-full bg-[#2959AA] px-3 py-2 text-xs font-medium text-white shadow-md hover:bg-[#1F4485]"
      >
        보낼 문구{" "}
        {pending > 0 ? `승인 대기 ${pending}` : `확인 필요 ${items.length}`}
      </button>
      {open && (
        <div
          className="fixed inset-0 z-50 flex items-center justify-center bg-black/30 p-4"
          onClick={() => setOpen(false)}
        >
          <div
            className="max-h-[90vh] w-full max-w-lg overflow-y-auto rounded-xl border border-[#D6D8DF] bg-white p-5 shadow-xl"
            onClick={(e) => e.stopPropagation()}
          >
            <div className="mb-3 flex items-center justify-between">
              <h2 className="text-sm font-bold text-[#1A1F36]">
                보낼 문구 승인
              </h2>
              <button
                onClick={() => setOpen(false)}
                className="text-lg leading-none text-[#9CA3AF] hover:text-[#1A1F36]"
              >
                ×
              </button>
            </div>
            {!data.sendEnabled && (
              <div className="mb-3 rounded border border-orange-200 bg-orange-50 p-2 text-[11px] text-orange-700">
                설정에서 &apos;카톡·메일 답장 발송&apos;이 꺼져 있어 보낼 수
                없어요. 버리기만 돼요.
              </div>
            )}
            {notice && (
              <div className="mb-3 text-[11px] text-[#2959AA]">{notice}</div>
            )}
            <div className="space-y-3">
              {items.map((item) => {
                const text = drafts[item.id] ?? item.text;
                const edited = text !== item.text;
                const busy = busyId === item.id;
                return (
                  <div
                    key={item.id}
                    className="rounded-lg border border-[#E8E9EC] p-3"
                  >
                    <div className="mb-1 flex items-center justify-between gap-2">
                      <div className="truncate text-xs font-semibold text-[#1A1F36]">
                        {item.roomName || item.chatId}
                      </div>
                      <div
                        className={`shrink-0 text-[10px] ${item.status === "pending" ? "text-[#6B7280]" : "text-red-600"}`}
                      >
                        {STATUS_LABEL[item.status]}
                      </div>
                    </div>
                    <div className="mb-2 text-[10px] text-[#9CA3AF]">
                      {new Date(item.createdAt).toLocaleString("ko-KR")}
                      {item.source ? ` · ${item.source}` : ""}
                    </div>
                    {item.status === "pending" ? (
                      <textarea
                        value={text}
                        onChange={(e) =>
                          setDrafts((d) => ({
                            ...d,
                            [item.id]: e.target.value,
                          }))
                        }
                        rows={Math.min(
                          12,
                          Math.max(3, text.split("\n").length + 1),
                        )}
                        className="w-full resize-y rounded border border-[#D6D8DF] p-2 text-xs leading-relaxed text-[#1A1F36]"
                      />
                    ) : (
                      <pre className="whitespace-pre-wrap rounded bg-[#F5F6F8] p-2 text-xs text-[#1A1F36]">
                        {item.text}
                      </pre>
                    )}
                    {item.error && (
                      <div className="mt-1 text-[10px] text-red-600">
                        {item.error} — 카톡에서 실제로 나갔는지 확인해 주세요.
                      </div>
                    )}
                    {confirmId === item.id ? (
                      <div className="mt-2 rounded border border-orange-200 bg-orange-50 p-2">
                        <div className="mb-2 text-[11px] text-orange-800">
                          「{item.roomName}」에{" "}
                          {edited ? "고친 문구를" : "이 문구를"} 지금 보낼까요?
                          보내면 되돌릴 수 없어요.
                        </div>
                        <div className="flex gap-2">
                          <button
                            disabled={busy}
                            onClick={() => act(item, "send")}
                            className="flex-1 rounded bg-[#2959AA] py-1.5 text-xs text-white hover:bg-[#1F4485] disabled:opacity-50"
                          >
                            {busy ? "보내는 중…" : "보내기"}
                          </button>
                          <button
                            disabled={busy}
                            onClick={() => setConfirmId(null)}
                            className="flex-1 rounded bg-[#E8E9EC] py-1.5 text-xs text-[#1A1F36]"
                          >
                            취소
                          </button>
                        </div>
                      </div>
                    ) : (
                      <div className="mt-2 flex gap-2">
                        {item.status === "pending" && (
                          <button
                            disabled={busy || !data.sendEnabled || !text.trim()}
                            onClick={() => setConfirmId(item.id)}
                            className="flex-1 rounded bg-[#2959AA] py-1.5 text-xs text-white hover:bg-[#1F4485] disabled:opacity-50"
                          >
                            {edited ? "고친 문구로 보내기" : "보내기"}
                          </button>
                        )}
                        {edited && item.status === "pending" && (
                          <button
                            disabled={busy}
                            onClick={() =>
                              setDrafts((d) => {
                                const next = { ...d };
                                delete next[item.id];
                                return next;
                              })
                            }
                            className="rounded bg-[#E8E9EC] px-3 py-1.5 text-xs text-[#1A1F36]"
                          >
                            원래대로
                          </button>
                        )}
                        <button
                          disabled={busy}
                          onClick={() => act(item, "discard")}
                          className="rounded bg-[#E8E9EC] px-3 py-1.5 text-xs text-[#1A1F36] hover:bg-[#D6D8DF] disabled:opacity-50"
                        >
                          버리기
                        </button>
                      </div>
                    )}
                  </div>
                );
              })}
            </div>
          </div>
        </div>
      )}
    </>
  );
}

/** 설정 창: 에이전트 토큰 발급 */
export function AgentTokenSection() {
  const isAdmin = useIsAdmin();
  const [issued, setIssued] = useState<boolean | null>(null);
  const [state, setState] = useState<"" | "busy" | "ok" | "fail">("");
  const [file, setFile] = useState("");

  useEffect(() => {
    if (!isAdmin) return;
    fetch("/api/send-queue", { cache: "no-store" })
      .then((r) => (r.ok ? r.json() : null))
      .then((d: { tokenIssued?: boolean } | null) =>
        setIssued(d ? !!d.tokenIssued : null),
      )
      .catch(() => setIssued(null));
  }, [isAdmin]);

  async function issue() {
    setState("busy");
    try {
      const res = await fetch("/api/send-queue", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ action: "issue-token" }),
      });
      const d = (await res.json()) as { tokenFile?: string };
      if (!res.ok) throw new Error();
      setIssued(true);
      setFile(d.tokenFile ?? "");
      setState("ok");
    } catch {
      setState("fail");
    }
  }

  if (!isAdmin) return null;
  return (
    <div className="pt-3 border-t border-[#E8E9EC]">
      <div className="text-xs font-medium text-[#1A1F36] mb-1">
        AI 문구 승인 대기열
      </div>
      <div className="text-[10px] text-[#9CA3AF] mb-2 leading-tight">
        Claude Code 의 /kakao-inbox send 가 문구를 바로 보내지 않고 여기
        대기열에 올린다. 보내기는 내가 눌러야만 나간다. 토큰으로는 올리기만
        된다.{" "}
        {issued === null ? "" : issued ? "토큰 발급됨." : "아직 토큰 없음."}
      </div>
      <button
        onClick={issue}
        disabled={state === "busy"}
        className="w-full py-1.5 text-xs rounded bg-[#E8E9EC] text-[#1A1F36] hover:bg-[#D6D8DF] disabled:opacity-50"
      >
        {state === "busy"
          ? "발급 중…"
          : issued
            ? "토큰 다시 발급 (이전 토큰 무효)"
            : "토큰 발급"}
      </button>
      {state === "ok" && (
        <div className="text-[10px] text-green-700 mt-1 break-all">
          발급했어요. 저장 위치: {file}
        </div>
      )}
      {state === "fail" && (
        <div className="text-[10px] text-red-600 mt-1">발급하지 못했어요</div>
      )}
    </div>
  );
}
