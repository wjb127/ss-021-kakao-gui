import { withTeamApi } from "@/lib/team-auth";
export const GET = withTeamApi(handleGET, "chat");
export const POST = withTeamApi(handlePOST, "admin");
// 방별 고객 메시지 자동 처리 토글 (오른쪽 패널)
// enabled: 이 방을 자동 처리 허용 목록(auto_dispatch_chats)에 넣을지
// deploy:  이 방은 자동 처리 때 배포까지 할지(auto_deploy_chats). 꺼져 있으면 빌드까지만 하고 배포는 세션에서 승인
import { NextRequest, NextResponse } from "next/server";
import { getProjectPaths, getSetting } from "@/lib/store";
import { autoDeployChats, autoDispatchChats, setRoomAutoFlag } from "@/lib/auto-dispatch";

export const dynamic = "force-dynamic";

function state(chatId: string) {
  return {
    enabled: autoDispatchChats().has(chatId),
    deploy: autoDeployChats().has(chatId),
    master: getSetting("auto_dispatch_enabled") === "1",
    projectPaths: getProjectPaths(chatId),
  };
}

async function handleGET(req: NextRequest) {
  const chatId = req.nextUrl.searchParams.get("chatId");
  if (!chatId) return NextResponse.json({ error: "chatId required" }, { status: 400 });
  return NextResponse.json(state(chatId));
}

async function handlePOST(req: NextRequest) {
  const { chatId, enabled, deploy } = (await req.json()) as { chatId?: string; enabled?: boolean; deploy?: boolean };
  if (!chatId) return NextResponse.json({ error: "chatId required" }, { status: 400 });
  if (typeof enabled === "boolean") {
    setRoomAutoFlag("auto_dispatch_chats", chatId, enabled);
    // 자동 처리를 끄면 자동배포도 같이 끈다 (다시 켰을 때 모르게 배포까지 가지 않게)
    if (!enabled) setRoomAutoFlag("auto_deploy_chats", chatId, false);
  }
  if (typeof deploy === "boolean") setRoomAutoFlag("auto_deploy_chats", chatId, deploy);
  return NextResponse.json(state(chatId));
}
