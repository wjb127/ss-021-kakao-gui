// 에이전트(Claude Code /kakao-inbox send)용 승인 대기열 입구.
// 쿠키 로그인 대신 토큰(관리자가 화면에서 발급)으로 연다. 토큰이 없으면 404(없는 척).
// 이 토큰으로 할 수 있는 건 '올리기'와 '자기 건 상태 보기'뿐이다. 보내기·고치기·버리기는 /api/send-queue(관리자 로그인)만.
import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { findSendTarget } from "@/lib/kakaocli";
import { getSetting } from "@/lib/store";
import { checkAgentToken, enqueue, getItem, pendingCount } from "@/lib/send-queue";
import { sendPush } from "@/lib/telegram";

export const dynamic = "force-dynamic";

const NO_STORE = { "Cache-Control": "no-store" };

function deny(ok: boolean | null) {
  return ok === null
    ? NextResponse.json({ error: "없음" }, { status: 404, headers: NO_STORE })
    : NextResponse.json({ error: "토큰이 틀려요" }, { status: 401, headers: NO_STORE });
}

// 올리기 {chatId, text, source?}
export async function POST(req: NextRequest) {
  const ok = checkAgentToken(req.headers.get("authorization"));
  if (!ok) return deny(ok);
  let body: { chatId?: unknown; text?: unknown; source?: unknown };
  try {
    body = await req.json();
  } catch {
    return NextResponse.json({ error: "요청 형식을 확인해 주세요" }, { status: 400, headers: NO_STORE });
  }
  const chatId = typeof body.chatId === "string" ? body.chatId.trim() : "";
  const text = typeof body.text === "string" ? body.text : "";
  const source = typeof body.source === "string" ? body.source : "";
  // 카카오 방만 (숫자 id). 외부 복원 방(manual_)은 카톡으로 못 보낸다
  if (!/^\d+$/.test(chatId)) {
    return NextResponse.json({ error: "카카오톡 방 id(숫자)만 올릴 수 있어요" }, { status: 400, headers: NO_STORE });
  }
  let target: Awaited<ReturnType<typeof findSendTarget>>;
  try {
    target = await findSendTarget(chatId);
  } catch {
    return NextResponse.json({ error: "카카오톡 방 목록을 읽지 못했어요" }, { status: 503, headers: NO_STORE });
  }
  if (!target) {
    return NextResponse.json({ error: "카카오톡에서 그 방을 찾을 수 없어요" }, { status: 404, headers: NO_STORE });
  }
  const result = enqueue({ chatId, roomName: target.chatName, text, source });
  if (!result.ok) {
    return NextResponse.json({ error: result.error }, { status: result.status, headers: NO_STORE });
  }
  if (!result.duplicate) {
    // 알림에는 본문을 넣지 않는다 (방 이름·건수·앱 링크만)
    const appUrl = getSetting("app_url") || "";
    void sendPush({
      title: "보낼 문구 승인 대기",
      message: `「${target.chatName}」 문구 1건이 승인을 기다려요 (대기 ${pendingCount()}건). 앱에서 확인하고 보내 주세요.`,
      click: appUrl || undefined,
    });
  }
  return NextResponse.json(
    { ok: true, id: result.item.id, status: result.item.status, roomName: result.item.roomName, duplicate: result.duplicate },
    { headers: NO_STORE },
  );
}

// 상태 보기 ?id=
export async function GET(req: NextRequest) {
  const ok = checkAgentToken(req.headers.get("authorization"));
  if (!ok) return deny(ok);
  const id = Number(req.nextUrl.searchParams.get("id"));
  const item = Number.isInteger(id) && id > 0 ? getItem(id) : null;
  if (!item) return NextResponse.json({ error: "없는 항목이에요" }, { status: 404, headers: NO_STORE });
  return NextResponse.json(
    {
      ok: true,
      id: item.id,
      status: item.status,
      roomName: item.roomName,
      edited: item.sentText !== null && item.sentText !== item.text,
      decidedAt: item.decidedAt,
      error: item.error,
    },
    { headers: NO_STORE },
  );
}
