import { withTeamApi } from "@/lib/team-auth";
export const GET = withTeamApi(handleGET, "admin");
export const POST = withTeamApi(handlePOST, "admin");
// 보낼 문구 승인 대기열 (관리자 화면용)
// GET: 대기·실패·최근 처리 목록
// POST {action:"send", id, shownHash, text?, confirmed:true}: 화면에 보인 원문(해시)과 서버 원문이 같을 때만 보낸다. text 를 주면 고친 문구로 보낸다
// POST {action:"discard", id}
// POST {action:"issue-token"}: 에이전트 토큰 발급 (이전 토큰 무효)
import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { sendKakaoFlow } from "@/lib/kakao-send-flow";
import { getSetting } from "@/lib/store";
import {
  MAX_TEXT,
  claimForSend,
  discard,
  getItem,
  hasAgentToken,
  issueAgentToken,
  listQueue,
  markFailed,
  markSent,
  releaseClaim,
  textHash,
  tokenFilePath,
} from "@/lib/send-queue";

export const dynamic = "force-dynamic";

async function handleGET() {
  const { open, recent } = listQueue();
  return NextResponse.json({
    open: open.map((item) => ({ ...item, textHash: textHash(item.text) })),
    recent,
    tokenIssued: hasAgentToken(),
    sendEnabled: getSetting("send_enabled") === "1",
  });
}

interface Body {
  action?: string;
  id?: number;
  shownHash?: string;
  text?: string;
  confirmed?: boolean;
}

async function handlePOST(req: NextRequest) {
  const body = (await req.json()) as Body;

  if (body.action === "issue-token") {
    issueAgentToken();
    return NextResponse.json({ ok: true, tokenFile: tokenFilePath() });
  }

  const id = Number(body.id);
  const item = Number.isInteger(id) && id > 0 ? getItem(id) : null;
  if (!item) return NextResponse.json({ error: "없는 항목이에요" }, { status: 404 });

  if (body.action === "discard") {
    if (!discard(id)) return NextResponse.json({ error: "이미 처리된 항목이에요" }, { status: 409 });
    return NextResponse.json({ ok: true });
  }

  if (body.action !== "send") return NextResponse.json({ error: "action 확인" }, { status: 400 });
  if (body.confirmed !== true) {
    return NextResponse.json({ error: "confirmed=true 필요 (확인창을 거친 뒤 호출)" }, { status: 400 });
  }
  // 화면에 보인 원문이 지금 서버 원문과 같아야 한다
  if (!body.shownHash || body.shownHash !== textHash(item.text)) {
    return NextResponse.json({ error: "문구가 바뀌었어요. 목록을 새로 고친 뒤 다시 확인해 주세요" }, { status: 409 });
  }
  const text = (typeof body.text === "string" ? body.text : item.text).replace(/\r\n/g, "\n").trim();
  if (!text) return NextResponse.json({ error: "보낼 문구가 비어 있어요" }, { status: 400 });
  if (text.length > MAX_TEXT) return NextResponse.json({ error: `문구는 ${MAX_TEXT}자까지예요` }, { status: 400 });
  if (getSetting("send_enabled") !== "1") {
    return NextResponse.json({ error: "자동발송 비활성. 설정에서 활성화 필요" }, { status: 403 });
  }
  // 두 화면에서 동시에 눌러도 한 번만
  if (!claimForSend(id)) return NextResponse.json({ error: "이미 처리 중이거나 처리된 항목이에요" }, { status: 409 });

  let result: Awaited<ReturnType<typeof sendKakaoFlow>>;
  try {
    result = await sendKakaoFlow(item.chatId, text, true);
  } catch (error) {
    // 어디서 끊겼는지 모른다 → 결과 모름(실패)으로 남긴다
    markFailed(id, "발송 결과를 확인하지 못했어요. 카톡에서 직접 확인해 주세요");
    throw error;
  }
  if (!result.ok) {
    // 헬퍼까지 갔으면 실제로 나갔을 수 있다 → 대기로 되돌리지 않고 실패로 남긴다
    if (result.reachedHelper) markFailed(id, result.error);
    else releaseClaim(id);
    return NextResponse.json({ error: result.error, reachedHelper: result.reachedHelper }, { status: result.status });
  }
  markSent(id, text, result.target);
  return NextResponse.json({ ok: true, target: result.target, message: result.message });
}
