import { withTeamApi } from "@/lib/team-auth";
export const GET = withTeamApi(handleGET, "admin");
export const POST = withTeamApi(handlePOST, "admin");
// 외부 알림 묶음(크몽·숨고) 조회·완료 처리. 관리자 전용 — 비관리자는 withTeamApi 가 403
import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import {
  getExternalThread,
  listExternalMessages,
  listExternalThreads,
  mergeExternalThreads,
  renameExternalThread,
  setExternalThreadStatus,
} from "@/lib/store";
import type { ExternalChannel, ExternalThreadStatus } from "@/lib/types";
import { kmongCollectorHealthy } from "@/lib/kmong-import";

export const dynamic = "force-dynamic";

// Desk 외부 화면은 크몽·숨고만 보여 준다 (카톡 묶음은 기존 대화 목록이 맡음)
const CHANNELS: ExternalChannel[] = ["kmong", "soomgo"];

function parseId(value: unknown): number | null {
  const n =
    typeof value === "string" && value.trim() !== "" ? Number(value) : value;
  return typeof n === "number" && Number.isSafeInteger(n) && n > 0 ? n : null;
}

/**
 * GET /api/external            → { threads }  (기본: 열린 묶음, ?status=open|done|all)
 * GET /api/external?id=<묶음>  → { thread, messages }
 */
async function handleGET(req: NextRequest) {
  const params = req.nextUrl.searchParams;
  if (params.has("id")) {
    const id = parseId(params.get("id"));
    if (id === null)
      return NextResponse.json(
        { error: "묶음 번호를 확인해 주세요." },
        { status: 400 },
      );
    const thread = getExternalThread(id);
    if (!thread || !CHANNELS.includes(thread.channel)) {
      return NextResponse.json(
        { error: "묶음을 찾지 못했어요." },
        { status: 404 },
      );
    }
    return NextResponse.json({ thread, messages: listExternalMessages(id) });
  }

  const statusParam = params.get("status") ?? "open";
  if (!["open", "done", "all"].includes(statusParam)) {
    return NextResponse.json(
      { error: "상태 값을 확인해 주세요." },
      { status: 400 },
    );
  }
  const limit = parseId(params.get("limit")) ?? 200;
  // 크몽 수집기가 정상이면 크몽 대화는 크몽 채널의 방(manual_kmong_*)으로 보이니 알림 묶음은 숨긴다
  const channels = kmongCollectorHealthy() ? CHANNELS.filter((c) => c !== "kmong") : CHANNELS;
  const threads = listExternalThreads({
    status:
      statusParam === "all" ? undefined : (statusParam as ExternalThreadStatus),
    channels,
    limit,
  });
  return NextResponse.json({ threads });
}

/**
 * POST /api/external { id, status?: "done" | "open" } — 기본은 완료 처리
 * POST /api/external { action: "merge", targetId, sourceIds: [..] } — 묶음 합치기
 * POST /api/external { action: "rename", id, title } — 묶음 제목 바꾸기 (고객 이름 등)
 *   (크몽 알림엔 보낸 사람 정보가 없어 한 대화가 쪼개진다. 사람·AI 가 나중에 합치는 용도)
 */
async function handlePOST(req: NextRequest) {
  let body: {
    id?: unknown;
    status?: unknown;
    action?: unknown;
    targetId?: unknown;
    sourceIds?: unknown;
    title?: unknown;
  };
  try {
    body = (await req.json()) as typeof body;
  } catch {
    return NextResponse.json(
      { error: "요청 형식을 확인해 주세요." },
      { status: 400 },
    );
  }
  if (body.action === "rename") {
    const id = parseId(body.id);
    const title = typeof body.title === "string" ? body.title.trim() : "";
    if (id === null || !title) {
      return NextResponse.json(
        { error: "묶음 번호와 제목을 확인해 주세요." },
        { status: 400 },
      );
    }
    const thread = getExternalThread(id);
    if (!thread || !CHANNELS.includes(thread.channel)) {
      return NextResponse.json(
        { error: "묶음을 찾지 못했어요." },
        { status: 404 },
      );
    }
    renameExternalThread(id, title);
    return NextResponse.json({ ok: true, thread: getExternalThread(id) });
  }
  if (body.action === "merge") {
    const targetId = parseId(body.targetId);
    const sourceIds = Array.isArray(body.sourceIds)
      ? body.sourceIds.map(parseId)
      : [];
    if (targetId === null || sourceIds.length === 0 || sourceIds.some((v) => v === null)) {
      return NextResponse.json(
        { error: "합칠 묶음 번호를 확인해 주세요." },
        { status: 400 },
      );
    }
    const target = getExternalThread(targetId);
    if (!target || !CHANNELS.includes(target.channel)) {
      return NextResponse.json(
        { error: "묶음을 찾지 못했어요." },
        { status: 404 },
      );
    }
    const result = mergeExternalThreads(targetId, sourceIds as number[]);
    if ("error" in result) {
      return NextResponse.json({ error: result.error }, { status: 400 });
    }
    return NextResponse.json({
      ok: true,
      moved: result.moved,
      thread: getExternalThread(targetId),
    });
  }
  const id = parseId(body.id);
  if (id === null)
    return NextResponse.json(
      { error: "묶음 번호를 확인해 주세요." },
      { status: 400 },
    );
  const status = body.status ?? "done";
  if (status !== "done" && status !== "open") {
    return NextResponse.json(
      { error: "상태 값을 확인해 주세요." },
      { status: 400 },
    );
  }
  const thread = getExternalThread(id);
  if (!thread || !CHANNELS.includes(thread.channel)) {
    return NextResponse.json(
      { error: "묶음을 찾지 못했어요." },
      { status: 404 },
    );
  }
  setExternalThreadStatus(id, status);
  return NextResponse.json({ ok: true, thread: getExternalThread(id) });
}
