"use client";
import { AutoDispatchToggles } from "./AutoDispatchToggles";
import { useIsAdmin } from "./TeamShell";

// AI 분석 패널 - 우측
import { useEffect, useRef, useState } from "react";
import type { Analysis, Chat, Message, Urgency } from "@/lib/types";
import { AI_ANALYSIS_ENABLED } from "@/lib/feature-flags";
import { ClaudeRunModal } from "./ClaudeRunModal";
import { WorkPanel } from "./WorkPanel";
import type { BoardState } from "@/lib/board-types";

interface Props {
  chat: Chat | null;
  onCloseMobile?: () => void;
  onBoardChange: (state: BoardState) => void;
  onOpenMessage: (id: string) => void;
  tabRequest?: { tab: "업무" | "답변"; sequence: number };
  settingsOpen?: boolean;
  onOpenSettings: () => void;
  onMessageSent: (message: Message) => void;
}

const URGENCY_STYLE: Record<Urgency, string> = {
  Low:      "bg-[#E8E9EC] text-[#6B7280]",
  Medium:   "bg-yellow-100 text-yellow-800 border border-yellow-300",
  High:     "bg-orange-100 text-orange-800 border border-orange-300",
  Critical: "bg-red-100 text-red-700 border border-red-300",
};

function formatTimestamp(iso: string): string {
  try { return new Date(iso).toLocaleString("ko-KR"); } catch { return iso; }
}

type Tab = "업무" | "분석" | "답변" | "메모" | "연동";
type Tone = "formal" | "casual" | "brief";

interface ProjectSuggestion {
  projectPath: string;
  name: string;
  confidence: number;
  reason: string;
  matchedTerms: string[];
  signals: string[];
}

const TONE_LABEL: Record<Tone, string> = {
  formal: "정중",
  casual: "친근",
  brief: "간결",
};

export function AIPanel({ chat, onCloseMobile, onBoardChange, onOpenMessage, tabRequest, settingsOpen, onOpenSettings, onMessageSent }: Props) {
  const [selectedTab, setTab] = useState<Tab>("업무");
  const tab = chat && chat.category !== "client" ? "답변" : selectedTab;
  const activeChatId = useRef(chat?.id);
  const sendingRef = useRef(false);
  useEffect(() => { activeChatId.current = chat?.id; }, [chat?.id]);
  useEffect(() => { if (tabRequest) setTab(tabRequest.tab); }, [tabRequest]);
  useEffect(() => {
    if (settingsOpen) return;
    let cancelled = false;
    fetch("/api/settings").then((res) => res.json())
      .then((settings) => { if (!cancelled) setSendEnabled(settings.send_enabled === "1"); })
      .catch(() => { if (!cancelled) setSendEnabled(false); });
    return () => { cancelled = true; };
  }, [settingsOpen]);

  // ── 분석 탭 ──────────────────────────────────────────────
  const [analysis, setAnalysis] = useState<Analysis | null>(null);
  const [loading, setLoading] = useState(false);
  const [checkedSet, setCheckedSet] = useState<Set<number>>(new Set());
  const [analyzeError, setAnalyzeError] = useState<string | null>(null);

  // ── 메모 탭 ──────────────────────────────────────────────
  const readOnly = !useIsAdmin();
  const [memo, setMemo] = useState("");
  const [memoSaved, setMemoSaved] = useState(false);
  const memoTimer = useRef<ReturnType<typeof setTimeout> | null>(null);

  // ── 답변 탭 ──────────────────────────────────────────────
  const [replyTone, setReplyTone] = useState<Tone>("casual");
  const [replyInstruction, setReplyInstruction] = useState("");
  const [replyDraft, setReplyDraft] = useState("");
  const [replyLoading, setReplyLoading] = useState(false);
  const [replyError, setReplyError] = useState<string | null>(null);
  const [replyCopied, setReplyCopied] = useState(false);
  const [sendEnabled, setSendEnabled] = useState(false);
  const [sendConfirmOpen, setSendConfirmOpen] = useState(false);
  const [sendStatus, setSendStatus] = useState<"" | "sending" | "sent" | "fail">("");
  const [sendError, setSendError] = useState<string | null>(null);

  // ── 연동 탭 ──────────────────────────────────────────────
  const [projectPaths, setProjectPaths] = useState<string[]>([]);
  const [dragPathIndex, setDragPathIndex] = useState<number | null>(null);
  const [newPath, setNewPath] = useState("");
  const [exportingPath, setExportingPath] = useState<string | null>(null);
  const [exportStatus, setExportStatus] = useState<Record<string, string>>({});
  const [claudeModalPath, setClaudeModalPath] = useState<string | null>(null);
  const [suggestingProjects, setSuggestingProjects] = useState(false);
  const [projectSuggestions, setProjectSuggestions] = useState<ProjectSuggestion[]>([]);
  const [suggestError, setSuggestError] = useState<string | null>(null);
  const [suggestScanCount, setSuggestScanCount] = useState(0);
  const [mappingCopied, setMappingCopied] = useState<"" | "ok" | "fail">("");

  // 채팅 변경 시 전체 초기화 + 데이터 로드
  useEffect(() => {
    setAnalysis(null);
    setCheckedSet(new Set());
    setAnalyzeError(null);
    setMemo("");
    setMemoSaved(false);
    setProjectPaths([]);
    setNewPath("");
    setExportStatus({});
    setProjectSuggestions([]);
    setSuggestError(null);
    setSuggestScanCount(0);
    setReplyDraft("");
    setReplyInstruction("");
    setReplyError(null);
    setReplyCopied(false);
    setReplyLoading(false);
    setSendStatus("");
    setSendError(null);
    setSendConfirmOpen(false);

    if (!chat || chat.category !== "client") return;

    let cancelled = false;
    (async () => {
      try {
        const [todosRes, pathRes, memoRes] = await Promise.all([
          fetch(`/api/todos?chatId=${encodeURIComponent(chat.id)}`),
          fetch(`/api/project-mapping?chatId=${encodeURIComponent(chat.id)}`),
          fetch(`/api/memo?chatId=${encodeURIComponent(chat.id)}`),
        ]);
        const todosData = (await todosRes.json()) as Analysis | null;
        const pathData  = (await pathRes.json()) as { paths: string[] };
        const memoData  = (await memoRes.json()) as { content: string };
        if (!cancelled) {
          setAnalysis(todosData || null);
          setProjectPaths(pathData.paths ?? []);
          setMemo(memoData.content ?? "");
        }
      } catch { /* 무시 */ }
    })();
    return () => { cancelled = true; };
  }, [chat?.id, chat?.category]);

  // ── 분석 ─────────────────────────────────────────────────
  async function runAnalyze() {
    if (!chat) return;
    setLoading(true);
    setAnalyzeError(null);
    try {
      const res = await fetch("/api/analyze", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ chatId: chat.id }),
      });
      const data = await res.json();
      if (!res.ok) setAnalyzeError(data?.error || "분석 실패");
      else { setAnalysis(data as Analysis); setCheckedSet(new Set()); }
    } catch (e) { setAnalyzeError(String(e)); }
    finally { setLoading(false); }
  }

  // ── 메모 자동저장 (1s debounce) ──────────────────────────
  function handleMemoChange(val: string) {
    setMemo(val);
    setMemoSaved(false);
    if (memoTimer.current) clearTimeout(memoTimer.current);
    memoTimer.current = setTimeout(async () => {
      if (!chat) return;
      await fetch("/api/memo", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ chatId: chat.id, content: val }),
      });
      setMemoSaved(true);
      setTimeout(() => setMemoSaved(false), 1500);
    }, 1000);
  }

  // ── 답변 초안 생성 ───────────────────────────────────────
  async function runDraftReply() {
    if (!chat || readOnly || replyLoading || sendingRef.current) return;
    const chatId = chat.id;
    setReplyLoading(true);
    setReplyError(null);
    try {
      const res = await fetch("/api/draft-reply", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          chatId: chat.id,
          tone: replyTone,
          instruction: replyInstruction.trim() || undefined,
        }),
      });
      const data = await res.json();
      if (activeChatId.current !== chatId) return;
      if (!res.ok) setReplyError(data?.error || "초안 생성 실패");
      else setReplyDraft(data.draft as string);
    } catch (e) {
      if (activeChatId.current === chatId) setReplyError(String(e));
    } finally {
      if (activeChatId.current === chatId) setReplyLoading(false);
    }
  }

  async function copyDraft() {
    if (!replyDraft.trim()) return;
    try {
      await navigator.clipboard.writeText(replyDraft);
      setReplyCopied(true);
      setTimeout(() => setReplyCopied(false), 1500);
    } catch {
      setSendError("복사하지 못했어요. 내용을 선택해서 복사해 주세요.");
    }
  }

  // 다른 Claude 세션에 붙여 넣을 '이 방을 그 프로젝트에 연결 + /km save' 요청 프롬프트
  async function copyMappingPrompt() {
    if (!chat) return;
    try {
      const res = await fetch(`/api/project-mapping?chatId=${encodeURIComponent(chat.id)}&prompt=1&name=${encodeURIComponent(chat.display_name ?? "")}`);
      const data = (await res.json()) as { prompt?: string; error?: string };
      if (!res.ok || !data.prompt) throw new Error(data.error || "prompt 없음");
      await navigator.clipboard.writeText(data.prompt);
      setMappingCopied("ok");
    } catch {
      setMappingCopied("fail");
    }
    setTimeout(() => setMappingCopied(""), 1500);
  }

  async function confirmSend() {
    if (!chat || readOnly || !sendEnabled || chat.id.startsWith("manual_") || !replyDraft.trim() || sendingRef.current) return;
    const chatId = chat.id;
    sendingRef.current = true;
    setSendConfirmOpen(false);
    setSendStatus("sending");
    setSendError(null);
    try {
      const res = await fetch("/api/send-message", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ chatId, text: replyDraft.trim(), confirmed: true }),
      });
      const data = await res.json() as { error?: string; message?: Message };
      if (!res.ok || !data.message) throw new Error(data.error || "발송 실패");
      onMessageSent(data.message);
      if (activeChatId.current === chatId) {
        setReplyDraft("");
        setSendStatus("sent");
      }
    } catch (e) {
      if (activeChatId.current === chatId) {
        setSendStatus("fail");
        setSendError(e instanceof Error ? e.message : "발송 실패");
      }
    } finally {
      sendingRef.current = false;
    }
  }

  // ── 연동 ─────────────────────────────────────────────────
  async function addPath() {
    if (!chat || !newPath.trim()) return;
    const res = await fetch("/api/project-mapping", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ chatId: chat.id, projectPath: newPath.trim() }),
    });
    const data = (await res.json()) as { paths: string[] };
    setProjectPaths(data.paths ?? []);
    setNewPath("");
  }

  async function addSuggestedPath(projectPath: string) {
    if (!chat) return;
    const res = await fetch("/api/project-mapping", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ chatId: chat.id, projectPath }),
    });
    const data = (await res.json()) as { paths: string[] };
    setProjectPaths(data.paths ?? []);
    setProjectSuggestions((prev) => prev.filter((item) => item.projectPath !== projectPath));
  }

  // 드래그로 순서 바꾸기 (첫 번째 = 1순위 = 자동 처리 대상)
  async function reorderPaths(from: number, to: number) {
    if (!chat || from === to) return;
    const next = [...projectPaths];
    const [moved] = next.splice(from, 1);
    next.splice(to, 0, moved);
    setProjectPaths(next);
    const res = await fetch("/api/project-mapping", {
      method: "PUT",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ chatId: chat.id, paths: next }),
    });
    const data = (await res.json().catch(() => ({}))) as { paths?: string[] };
    if (data.paths) setProjectPaths(data.paths);
  }

  async function removePath(p: string) {
    if (!chat) return;
    const res = await fetch("/api/project-mapping", {
      method: "DELETE",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ chatId: chat.id, projectPath: p }),
    });
    const data = (await res.json()) as { paths: string[] };
    setProjectPaths(data.paths ?? []);
  }

  async function exportContext(p: string) {
    if (!chat) return;
    setExportingPath(p);
    try {
      const res = await fetch("/api/save-context", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ chatId: chat.id, displayName: chat.display_name, projectPath: p }),
      });
      const data = (await res.json()) as { ok?: boolean; error?: string };
      setExportStatus((prev) => ({
        ...prev,
        [p]: res.ok ? "✓ 저장됨" : `오류: ${data.error || "실패"}`,
      }));
    } catch (e) {
      setExportStatus((prev) => ({ ...prev, [p]: `오류: ${String(e)}` }));
    } finally { setExportingPath(null); }
  }

  async function suggestProjects() {
    if (!chat) return;
    setSuggestingProjects(true);
    setSuggestError(null);
    try {
      const res = await fetch("/api/suggest-projects", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ chatId: chat.id, displayName: chat.display_name }),
      });
      const data = (await res.json()) as {
        suggestions?: ProjectSuggestion[];
        scanned?: number;
        error?: string;
      };
      if (!res.ok) {
        setSuggestError(data.error || "추천 실패");
        setProjectSuggestions([]);
      } else {
        setProjectSuggestions(data.suggestions ?? []);
        setSuggestScanCount(data.scanned ?? 0);
        if ((data.suggestions?.length ?? 0) === 0) {
          setSuggestError(data.error || "매칭되는 프로젝트를 못 찾음");
        }
      }
    } catch (e) {
      setSuggestError(String(e));
      setProjectSuggestions([]);
    } finally {
      setSuggestingProjects(false);
    }
  }

  // ── 빈 상태 ──────────────────────────────────────────────
  if (!chat) {
    return (
      <div className="w-full h-full bg-white border-l border-[#D6D8DF] p-4 text-xs text-[#6B7280] relative">
        {onCloseMobile && (
          <button
            onClick={onCloseMobile}
            className="md:hidden absolute top-2 right-2 text-[#9CA3AF] hover:text-[#1A1F36] text-xl leading-none"
            aria-label="닫기"
          >
            ×
          </button>
        )}
        채팅을 선택하면 업무 정보를 확인할 수 있어요.
      </div>
    );
  }


  return (
    <div className="w-full h-full bg-white border-l border-[#D6D8DF] flex flex-col">
      {/* 헤더 */}
      <div className="px-3 pt-3 pb-0 border-b border-[#D6D8DF] bg-white">
        <div className="flex items-start justify-between gap-2 mb-2">
          <div className="text-xs font-semibold text-[#1A1F36] truncate flex-1">
            {chat.display_name || `(채팅방)`}
          </div>
          {onCloseMobile && (
            <button
              onClick={onCloseMobile}
              className="md:hidden text-[#9CA3AF] hover:text-[#1A1F36] text-lg leading-none shrink-0"
              aria-label="닫기"
            >
              ×
            </button>
          )}
        </div>
        {/* 탭 */}
        <div className="flex gap-0">
          {((chat.category === "client" ? ["업무", "분석", "답변", "메모", "연동"] : ["답변"]) as Tab[]).map((t) => (
            <button
              key={t}
              onClick={() => setTab(t)}
              className={`flex-1 text-[11px] py-1.5 transition-colors border-b-2 ${
                tab === t
                  ? "border-[#2959AA] text-[#2959AA] font-semibold"
                  : "border-transparent text-[#6B7280] hover:text-[#1A1F36]"
              }`}
            >
              {t}
            </button>
          ))}
        </div>
      </div>

      {chat.category === "client" && <WorkPanel key={chat.id} chat={chat} active={tab === "업무"} onBoardChange={onBoardChange} onOpenMessage={onOpenMessage} onMemo={() => setTab("메모")} />}
      {/* 탭 컨텐츠 */}
      <div className={tab === "업무" ? "hidden" : "flex-1 min-h-0 overflow-y-auto"}>

        {/* ── 분석 탭 ── */}
        {tab === "분석" && (
          <div className="p-3 space-y-3">
            {readOnly && !analysis && !loading && <p className="text-xs text-slate-500">저장된 분석이 없어요.</p>}
            {!analysis && !loading && (
              <button
                data-admin-only
                onClick={runAnalyze}
                disabled={!AI_ANALYSIS_ENABLED}
                className="w-full py-2 bg-[#2959AA] hover:bg-[#1D3F7A] text-white text-sm rounded transition-colors disabled:bg-[#D6D8DF] disabled:text-[#6B7280] disabled:cursor-not-allowed"
              >
                {AI_ANALYSIS_ENABLED ? "AI 분석하기" : "AI 분석 비활성화됨"}
              </button>
            )}
            {loading && (
              <div className="text-center py-8">
                <div className="inline-block w-6 h-6 border-2 border-[#D6D8DF] border-t-[#2959AA] rounded-full animate-spin" />
                <div className="text-xs text-[#6B7280] mt-2">분석 중...</div>
              </div>
            )}
            {analyzeError && (
              <div className="text-xs text-red-600 bg-red-50 border border-red-200 rounded p-2">
                {analyzeError}
              </div>
            )}
            {analysis && !loading && (
              <>
                <div>
                  <div className="text-[10px] text-[#6B7280] mb-1">요약</div>
                  <div className="text-sm text-[#1A1F36] bg-[#F5F6F8] border border-[#D6D8DF] rounded p-2">
                    {analysis.summary}
                  </div>
                </div>
                <div>
                  <div className="text-[10px] text-[#6B7280] mb-1">긴급도</div>
                  <span className={`inline-block text-xs font-semibold px-2 py-1 rounded ${URGENCY_STYLE[analysis.urgency]}`}>
                    {analysis.urgency}
                  </span>
                </div>
                {analysis.nextAction && (
                  <div>
                    <div className="text-[10px] text-[#6B7280] mb-1">다음 액션</div>
                    <div className="text-sm text-yellow-800 bg-yellow-50 border border-yellow-200 rounded p-2 font-medium">
                      {analysis.nextAction}
                    </div>
                  </div>
                )}
                {analysis.todos.length > 0 && (
                  <div>
                    <div className="text-[10px] text-[#6B7280] mb-1">TODO ({analysis.todos.length})</div>
                    <ul className="space-y-1">
                      {analysis.todos.map((t, i) => {
                        const checked = checkedSet.has(i);
                        return (
                          <li key={i} className="flex items-start gap-2 text-xs text-[#1A1F36] bg-[#F5F6F8] border border-[#D6D8DF] rounded p-2">
                            <input disabled={readOnly}
                              type="checkbox"
                              checked={checked}
                              onChange={() => {
                                const next = new Set(checkedSet);
                                if (checked) next.delete(i); else next.add(i);
                                setCheckedSet(next);
                              }}
                              className="mt-0.5 shrink-0 accent-[#2959AA]"
                            />
                            <span className={checked ? "line-through text-[#9CA3AF]" : ""}>{t}</span>
                          </li>
                        );
                      })}
                    </ul>
                  </div>
                )}
                <div className="pt-2 border-t border-[#D6D8DF] flex items-center justify-between">
                  <span className="text-[10px] text-[#9CA3AF]">{formatTimestamp(analysis.analyzedAt)}</span>
                  <button
                    data-admin-only
                    onClick={runAnalyze}
                    disabled={!AI_ANALYSIS_ENABLED}
                    className="text-[10px] px-2 py-1 bg-[#E8E9EC] hover:bg-[#D6D8DF] text-[#1A1F36] rounded transition-colors disabled:text-[#9CA3AF] disabled:cursor-not-allowed"
                  >
                    {AI_ANALYSIS_ENABLED ? "재분석" : "비활성"}
                  </button>
                </div>
              </>
            )}
          </div>
        )}

        {/* ── 답변 탭 ── */}
        {tab === "답변" && (
          <div className="p-3 space-y-3">
            {readOnly && <p className="text-xs text-slate-500">답변 작성과 발송은 관리자만 할 수 있어요.</p>}
            {/* 초안 */}
              <div>
                <div className="flex items-center justify-between mb-1">
                  <div className="text-[10px] text-[#6B7280]">답변 내용</div>
                  <button
                    onClick={copyDraft}
                    disabled={!replyDraft.trim()}
                    className={`text-[10px] px-2 py-0.5 rounded transition-colors ${
                      replyCopied
                        ? "bg-green-500 text-white"
                        : "bg-[#E8E9EC] hover:bg-[#D6D8DF] text-[#1A1F36]"
                    }`}
                  >
                    {replyCopied ? "✓ 복사됨" : "복사"}
                  </button>
                </div>
                <textarea readOnly={readOnly}
                  value={replyDraft}
                  aria-label="답변 내용"
                  placeholder="답변을 직접 입력하거나 아래에서 초안을 생성하세요"
                  disabled={sendStatus === "sending" || replyLoading}
                  onChange={(e) => { setReplyDraft(e.target.value); setSendStatus(""); setSendError(null); setReplyCopied(false); }}
                  className="w-full text-sm text-[#1A1F36] bg-white border border-[#D6D8DF] rounded p-2 resize-none focus:outline-none focus:border-[#2959AA] leading-5"
                  rows={8}
                />
                <div className="text-[9px] text-[#9CA3AF] mt-1 leading-tight">
                  가격과 일정은 발송 전에 확인해 주세요.
                </div>

                {/* 카톡 자동 발송 */}
                <div className="mt-2 pt-2 border-t border-[#E8E9EC]">
                  <button
                    data-admin-only
                    onClick={() => setSendConfirmOpen(true)}
                    disabled={readOnly || replyLoading || !sendEnabled || sendStatus === "sending" || !replyDraft.trim() || chat.id.startsWith("manual_")}
                    className={`w-full py-1.5 text-xs rounded transition-colors ${
                      sendStatus === "sent"
                        ? "bg-green-500 text-white"
                        : sendStatus === "fail"
                          ? "bg-red-500 text-white"
                          : "bg-orange-500 hover:bg-orange-600 text-white disabled:bg-[#9CA3AF]"
                    }`}
                    title={
                      !sendEnabled
                        ? "설정 모달에서 자동발송 활성화 필요"
                        : chat.id.startsWith("manual_")
                          ? "수동 채팅(크몽 등)은 카톡 발송 불가"
                          : "선택한 채팅방으로 발송"
                    }
                  >
                    {sendStatus === "sending"
                      ? "발송 중..."
                      : sendStatus === "sent"
                        ? "✓ 발송 완료"
                        : sendStatus === "fail"
                          ? "✗ 실패"
                          : "카카오톡으로 발송"}
                  </button>
                  {sendError && (
                    <div className="text-[10px] text-red-600 bg-red-50 border border-red-200 rounded p-1.5 mt-1">
                      {sendError}
                    </div>
                  )}
                  {chat.id.startsWith("manual_") ? (
                    <p className="text-[11px] text-[#6B7280] mt-2">답변을 복사해서 원래 대화에 붙여넣어 주세요.</p>
                  ) : !sendEnabled && !readOnly && (
                    <button onClick={onOpenSettings} className="mt-2 text-xs text-[#2959AA] underline">발송 설정 열기</button>
                  )}
                </div>
              </div>

            <details className="border-t border-[#E8E9EC] pt-3">
              <summary className="cursor-pointer text-xs text-[#6B7280]">답변 초안 생성</summary>
              <div className="space-y-3 pt-3">
            {/* 톤 토글 */}
            <div>
              <div className="text-[10px] text-[#6B7280] mb-1">톤</div>
              <div className="flex gap-1">
                {(["formal", "casual", "brief"] as Tone[]).map((t) => (
                  <button
                    key={t}
                    onClick={() => setReplyTone(t)}
                    className={`flex-1 py-1.5 text-[11px] rounded transition-colors ${
                      replyTone === t
                        ? "bg-[#2959AA] text-white"
                        : "bg-[#E8E9EC] text-[#1A1F36] hover:bg-[#D6D8DF]"
                    }`}
                  >
                    {TONE_LABEL[t]}
                  </button>
                ))}
              </div>
            </div>

            {/* 추가 지시 */}
            <div>
              <div className="text-[10px] text-[#6B7280] mb-1">추가 지시 (선택)</div>
              <textarea readOnly={readOnly}
                value={replyInstruction}
                onChange={(e) => setReplyInstruction(e.target.value)}
                placeholder="예: 견적 보내겠다고 말하기 / 일정 다음 주로 미루기"
                className="w-full text-xs text-[#1A1F36] bg-[#F5F6F8] border border-[#D6D8DF] rounded p-2 resize-none focus:outline-none focus:border-[#2959AA] placeholder-[#9CA3AF] leading-5"
                rows={2}
              />
            </div>

            {/* 생성 버튼 */}
            <button
              data-admin-only
              onClick={runDraftReply}
              disabled={readOnly || replyLoading || sendStatus === "sending"}
              className="w-full py-2 bg-[#2959AA] hover:bg-[#1D3F7A] text-white text-sm rounded transition-colors disabled:bg-[#9CA3AF]"
            >
              {replyLoading ? "생성 중..." : replyDraft ? "다시 생성" : "답변 초안 생성"}
            </button>

            {replyError && (
              <div className="text-xs text-red-600 bg-red-50 border border-red-200 rounded p-2">
                {replyError}
              </div>
            )}

              </div>
            </details>

            {/* 발송 확인 모달 */}
            {sendConfirmOpen && (
              <div className="fixed inset-0 z-[60] flex items-center justify-center bg-black/40 p-4">
                <div className="bg-white rounded-xl shadow-xl w-full max-w-sm border border-[#D6D8DF] p-5">
                  <div className="text-sm font-bold text-[#1A1F36] mb-2">
                    카톡 발송 확인
                  </div>
                  <div className="text-xs text-[#6B7280] mb-3 leading-5">
                    <span className="font-semibold text-[#1A1F36]">{chat.display_name || chat.id}</span>에 아래 답변을 보낼까요? 발송할 대상과 내용을 확인해 주세요.
                  </div>
                  <div className="bg-[#F5F6F8] border border-[#D6D8DF] rounded p-2 mb-3 max-h-32 overflow-y-auto">
                    <div className="text-[10px] text-[#6B7280] mb-1">미리보기</div>
                    <div className="text-xs text-[#1A1F36] whitespace-pre-wrap break-words">
                      {replyDraft}
                    </div>
                  </div>
                  <div className="flex gap-2">
                    <button
                      onClick={() => setSendConfirmOpen(false)}
                      className="flex-1 py-1.5 text-xs rounded bg-[#E8E9EC] text-[#1A1F36] hover:bg-[#D6D8DF]"
                    >
                      취소
                    </button>
                    <button
                      data-admin-only
                      onClick={confirmSend}
                      className="flex-1 py-1.5 text-xs rounded bg-orange-500 text-white hover:bg-orange-600"
                    >
                      발송
                    </button>
                  </div>
                </div>
              </div>
            )}
          </div>
        )}

        {/* ── 메모 탭 ── */}
        {tab === "메모" && (
          <div className="p-3 flex flex-col h-full">
            <div className="flex items-center justify-between mb-1.5">
              <div className="text-[10px] text-[#6B7280]">고객 메모 (자동저장)</div>
              {memoSaved && (
                <span className="text-[9px] text-green-600">저장됨</span>
              )}
            </div>
            <textarea readOnly={readOnly}
              value={memo}
              onChange={(e) => handleMemoChange(e.target.value)}
              placeholder={"프로젝트 요약, 고객 성향, 주의사항 등\n자유롭게 메모하세요"}
              className="flex-1 w-full min-h-[300px] text-xs text-[#1A1F36] bg-[#F5F6F8] border border-[#D6D8DF] rounded p-2 resize-none focus:outline-none focus:border-[#2959AA] placeholder-[#9CA3AF] leading-5"
            />
          </div>
        )}

        {/* ── 연동 탭 ── */}
        {tab === "연동" && (
          <div className="p-3 space-y-2">
            <AutoDispatchToggles key={`${chat.id}#${projectPaths.length}`} chatId={chat.id} roomName={chat.display_name ?? ""} readOnly={readOnly} />
            <div className="flex items-center justify-between gap-2 mb-1">
              <div className="text-[10px] text-[#6B7280]">프로젝트 경로 연동</div>
              <button
                onClick={copyMappingPrompt}
                className={`ml-auto text-[10px] px-2 py-1 rounded transition-colors ${mappingCopied === "ok" ? "bg-green-500 text-white" : mappingCopied === "fail" ? "bg-red-100 text-red-600" : "bg-[#E8E9EC] hover:bg-[#D6D8DF] text-[#1A1F36]"}`}
                title="프로젝트 세션에 붙여 넣으면 이 방을 그 프로젝트에 연결하고 /km save 까지 한다"
              >
                {mappingCopied === "ok" ? "✓ 복사됨" : mappingCopied === "fail" ? "복사 실패" : "매핑 요청 복사"}
              </button>
              <button
                data-admin-only
                onClick={suggestProjects}
                disabled={suggestingProjects}
                className="text-[10px] px-2 py-1 rounded bg-[#E8E9EC] hover:bg-[#D6D8DF] text-[#1A1F36] disabled:bg-[#9CA3AF] disabled:text-white transition-colors"
              >
                {suggestingProjects ? "추천 중..." : "자동추천"}
              </button>
            </div>
            {(projectSuggestions.length > 0 || suggestError) && (
              <div className="space-y-1">
                {projectSuggestions.map((item) => {
                  const alreadyMapped = projectPaths.includes(item.projectPath);
                  return (
                    <div key={item.projectPath} className="bg-blue-50 border border-blue-100 rounded p-1.5">
                      <div className="flex items-center gap-1">
                        <span className="flex-1 min-w-0 text-[10px] font-semibold text-[#1A1F36] truncate" title={item.projectPath}>
                          {item.name}
                        </span>
                        <span className="text-[9px] text-[#2959AA] shrink-0">{item.confidence}%</span>
                        <button
                          data-admin-only
                          onClick={() => addSuggestedPath(item.projectPath)}
                          disabled={alreadyMapped}
                          className="text-[9px] px-1.5 py-0.5 rounded bg-[#2959AA] hover:bg-[#1D3F7A] text-white disabled:bg-green-500 transition-colors shrink-0"
                        >
                          {alreadyMapped ? "적용됨" : "적용"}
                        </button>
                      </div>
                      <div className="text-[9px] text-[#6B7280] truncate mt-0.5">{item.reason}</div>
                      <div className="text-[9px] text-[#9CA3AF] truncate mt-0.5">{item.projectPath}</div>
                    </div>
                  );
                })}
                {suggestError && (
                  <div className="text-[9px] text-red-600 bg-red-50 border border-red-100 rounded p-1.5">
                    {suggestError}{suggestScanCount > 0 ? ` · 스캔 ${suggestScanCount}개` : ""}
                  </div>
                )}
              </div>
            )}
            {projectPaths.length > 0 && (
              <ul className="space-y-1">
                {projectPaths.map((p, i) => {
                  const status = exportStatus[p];
                  const isExporting = exportingPath === p;
                  const isOk = status === "✓ 저장됨";
                  return (
                    <li
                      key={p}
                      draggable={!readOnly && projectPaths.length > 1}
                      onDragStart={() => setDragPathIndex(i)}
                      onDragEnd={() => setDragPathIndex(null)}
                      onDragOver={(e) => {
                        if (dragPathIndex !== null) e.preventDefault();
                      }}
                      onDrop={(e) => {
                        e.preventDefault();
                        if (dragPathIndex !== null) void reorderPaths(dragPathIndex, i);
                        setDragPathIndex(null);
                      }}
                      className={`bg-[#F5F6F8] border rounded p-1.5 ${dragPathIndex === i ? "opacity-50" : ""} ${dragPathIndex !== null && dragPathIndex !== i ? "border-[#2959AA] border-dashed" : "border-[#D6D8DF]"}`}
                    >
                      <div className="flex items-center gap-1">
                        {!readOnly && projectPaths.length > 1 && (
                          <span className="shrink-0 cursor-grab text-[10px] text-[#9CA3AF]" title="끌어서 순서 바꾸기">
                            ⠿
                          </span>
                        )}
                        {i === 0 ? (
                          <span className="shrink-0 rounded bg-[#2959AA] px-1 text-[9px] font-semibold text-white" title="자동 처리는 1순위 프로젝트 세션에 들어간다. 다른 프로젝트 요청은 /km 으로 넘긴다">
                            1순위 · 자동 실행
                          </span>
                        ) : (
                          <span className="shrink-0 rounded bg-[#E8E9EC] px-1 text-[9px] text-[#6B7280]">
                            {i + 1}순위
                          </span>
                        )}
                        <span className="flex-1 text-[10px] text-[#1A1F36] truncate" title={p}>
                          {p.split("/").pop() || p}
                        </span>
                        <button
                          data-admin-only
                          onClick={() => exportContext(p)}
                          disabled={isExporting}
                          className={`text-[10px] px-1.5 py-0.5 rounded shrink-0 transition-colors ${
                            isOk
                              ? "bg-green-500 text-white"
                              : "bg-[#E8E9EC] hover:bg-[#D6D8DF] text-[#1A1F36] disabled:bg-[#9CA3AF]"
                          }`}
                          title="KAKAO_CONTEXT.md 저장만"
                        >
                          {isExporting ? "…" : isOk ? "저장됨" : "내보내기"}
                        </button>
                        <button
                          data-admin-only
                          onClick={() => setClaudeModalPath(p)}
                          className="text-[10px] px-1.5 py-0.5 rounded bg-[#2959AA] hover:bg-[#1D3F7A] text-white shrink-0 transition-colors"
                          title="컨텍스트 저장 + Claude 원격 실행"
                        >
                          Claude
                        </button>
                        <button
                          data-admin-only
                          onClick={() => removePath(p)}
                          className="text-[10px] px-1.5 py-0.5 rounded bg-[#E8E9EC] hover:bg-red-100 hover:text-red-600 text-[#6B7280] shrink-0 transition-colors"
                        >
                          ×
                        </button>
                      </div>
                      <div className="text-[9px] text-[#9CA3AF] truncate mt-0.5">{p}</div>
                      {status && !isOk && (
                        <div className="text-[9px] text-red-600 mt-0.5">{status}</div>
                      )}
                    </li>
                  );
                })}
              </ul>
            )}
            <div className="flex gap-1">
              <input disabled={readOnly}
                type="text"
                value={newPath}
                onChange={(e) => setNewPath(e.target.value)}
                onKeyDown={(e) => { if (e.key === "Enter") addPath(); }}
                placeholder="/Users/me/project/my-app"
                className="flex-1 text-[10px] px-2 py-1 border border-[#D6D8DF] rounded bg-[#F5F6F8] text-[#1A1F36] placeholder-[#9CA3AF] focus:outline-none focus:border-[#2959AA]"
              />
              <button
                data-admin-only
                onClick={addPath}
                disabled={!newPath.trim()}
                className="text-xs px-2 py-1 rounded bg-[#2959AA] hover:bg-[#1D3F7A] text-white disabled:bg-[#9CA3AF] transition-colors shrink-0"
              >
                +
              </button>
            </div>
            <div className="text-[9px] text-[#9CA3AF] mt-1">
              내보내기: KAKAO_CONTEXT.md만 저장. Claude: 컨텍스트 저장 + claude CLI 실행
            </div>
          </div>
        )}

      </div>

      {/* Claude 실행 모달 */}
      {claudeModalPath && (
        <ClaudeRunModal
          open={!!claudeModalPath}
          onClose={() => setClaudeModalPath(null)}
          chatId={chat.id}
          displayName={chat.display_name || chat.id}
          projectPath={claudeModalPath}
        />
      )}
    </div>
  );
}
