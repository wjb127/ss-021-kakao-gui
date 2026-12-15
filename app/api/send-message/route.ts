import { withTeamApi } from "@/lib/team-auth";
export const POST = withTeamApi(handlePOST, "admin");
// 카카오톡 자동 발송 (프로젝트 전용 macOS 접근성 헬퍼)
// 안전장치(lib/kakao-send-flow.ts):
//  - settings.send_enabled === "1" 필수
//  - body.confirmed === true 필수 (UI에서 사용자 확인 후만 호출)
//  - chatId로 실제 채팅방을 다시 확인한 뒤 발송

import { NextRequest, NextResponse } from "next/server";
import { sendKakaoFlow } from "@/lib/kakao-send-flow";

export const dynamic = "force-dynamic";

interface Body {
  chatId?: string;
  text?: string;
  confirmed?: boolean;
}

async function handlePOST(req: NextRequest) {
  const { chatId, text, confirmed } = (await req.json()) as Body;
  const result = await sendKakaoFlow(chatId ?? "", text ?? "", confirmed === true);
  if (!result.ok) {
    return NextResponse.json({ error: result.error }, { status: result.status });
  }
  return NextResponse.json({ ok: true, message: result.message, target: result.target });
}
