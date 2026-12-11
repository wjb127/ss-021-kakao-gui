import { withTeamApi } from "@/lib/team-auth";
export const GET = withTeamApi(handleGET, "chat");
export const POST = withTeamApi(handlePOST, "admin");
// 방별 고객 메시지 자동 처리 토글 (오른쪽 패널)
// enabled: 이 방을 자동 처리 허용 목록(auto_dispatch_chats)에 넣을지
// deploy:  이 방은 자동 처리 때 배포까지 할지(auto_deploy_chats). 꺼져 있으면 빌드까지만 하고 배포는 세션에서 승인
// replyOnly: 구현 없이 응대문구만 만들지(auto_reply_only_chats). 자동배포와 함께 켤 수 없다
import { NextRequest, NextResponse } from "next/server";
import { getProjectPaths, getSetting } from "@/lib/store";
import {
  autoDeployChats,
  autoDispatchChats,
  autoDispatchStatus,
  autoReplyOnlyChats,
  cancelAutoDispatch,
  runAutoDispatchNow,
  setRoomAutoFlag,
} from "@/lib/auto-dispatch";

export const dynamic = "force-dynamic";

function state(chatId: string) {
  return {
    enabled: autoDispatchChats().has(chatId),
    deploy: autoDeployChats().has(chatId),
    replyOnly: autoReplyOnlyChats().has(chatId),
    master: getSetting("auto_dispatch_enabled") === "1",
    projectPaths: getProjectPaths(chatId),
    // 남은 대기 시간·세션 상태·최근 처리 기록 (패널에서 도는지 확인용)
    status: autoDispatchStatus(chatId),
  };
}

async function handleGET(req: NextRequest) {
  const chatId = req.nextUrl.searchParams.get("chatId");
  if (!chatId) return NextResponse.json({ error: "chatId required" }, { status: 400 });
  return NextResponse.json(state(chatId));
}

async function handlePOST(req: NextRequest) {
  const { chatId, enabled, deploy, replyOnly, action, roomName } = (await req.json()) as {
    chatId?: string;
    enabled?: boolean;
    deploy?: boolean;
    replyOnly?: boolean;
    action?: "run_now" | "cancel";
    roomName?: string;
  };
  if (!chatId) return NextResponse.json({ error: "chatId required" }, { status: 400 });
  // 지금 실행: 2분 대기를 건너뛰고 바로 세션에 넣는다 / 취소: 대기 중인 처리를 지운다
  if (action === "run_now") {
    const r = await runAutoDispatchNow(chatId, roomName ?? "");
    return NextResponse.json({ ...state(chatId), actionResult: r });
  }
  if (action === "cancel") {
    const ok = cancelAutoDispatch(chatId);
    return NextResponse.json({ ...state(chatId), actionResult: { ok, message: ok ? "대기 중인 처리를 취소했어요." : "취소할 대기열이 없거나 처리 중이에요." } });
  }
  if (typeof enabled === "boolean") {
    setRoomAutoFlag("auto_dispatch_chats", chatId, enabled);
    // 자동 처리를 끄면 자동배포도 같이 끈다 (다시 켰을 때 모르게 배포까지 가지 않게)
    if (!enabled) {
      setRoomAutoFlag("auto_deploy_chats", chatId, false);
      setRoomAutoFlag("auto_reply_only_chats", chatId, false);
    }
  }
  // 응대문구만과 자동배포는 함께 켤 수 없다: 하나를 켜면 다른 하나를 끈다
  if (typeof deploy === "boolean") {
    setRoomAutoFlag("auto_deploy_chats", chatId, deploy);
    if (deploy) setRoomAutoFlag("auto_reply_only_chats", chatId, false);
  }
  if (typeof replyOnly === "boolean") {
    setRoomAutoFlag("auto_reply_only_chats", chatId, replyOnly);
    if (replyOnly) setRoomAutoFlag("auto_deploy_chats", chatId, false);
  }
  return NextResponse.json(state(chatId));
}
