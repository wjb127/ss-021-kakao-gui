import { withTeamApi } from "@/lib/team-auth";
import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { fetchMessageAttachment } from "@/lib/attachment-fetch";

export const POST = withTeamApi(handlePOST, "chat");
export const dynamic = "force-dynamic";
export const runtime = "nodejs";
export const maxDuration = 60;

// 다운로드 로직은 lib/attachment-fetch.ts (자동 처리도 같이 쓴다)
async function handlePOST(req: NextRequest) {
  let body: { chatId?: string; messageId?: string; force?: boolean } = {};
  try {
    body = await req.json();
  } catch {
    return NextResponse.json({ error: "요청 형식 오류" }, { status: 400 });
  }
  const r = await fetchMessageAttachment(body.chatId, body.messageId, body.force);
  return NextResponse.json(r.body, { status: r.status });
}
