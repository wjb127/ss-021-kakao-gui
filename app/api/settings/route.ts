import { withTeamApi } from "@/lib/team-auth";
import type { TeamUser } from "@/lib/team-types";
export const GET = withTeamApi(handleGET, "member");
export const POST = withTeamApi(handlePOST, "admin");
// 앱 전역 설정 (텔레그램 봇, 워커 on/off 등)
import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { getSetting, setSetting } from "@/lib/store";

export const dynamic = "force-dynamic";

const KEYS = [
  "telegram_bot_token",
  "telegram_chat_id",
  "telegram_enabled",
  "worker_enabled",
  "app_url",
  "claude_skip_permissions",
  "send_enabled",
  "poll_interval_sec",
  "extract_enabled",
  "extract_daily_max",
  // 외부 알림(크몽·숨고·미분류 카톡) 텔레그램 전송. 기본 꺼짐 — 레이더 병행 기간 중복 알림 방지
  "external_notify_enabled",
  // 고객 메시지 자동 처리(5분 모아 프로젝트 Claude 세션에 /st·/km). 기본 꺼짐
  "auto_dispatch_enabled",
  // 자동 처리 때 배포까지 할지. 꺼져 있으면 빌드까지만 하고 배포는 세션에서 승인
  "auto_deploy_enabled",
  // 자동 처리를 허용한 방 ID (쉼표 구분). 이 방들만 자동 처리한다
  "auto_dispatch_chats",
] as const;

async function handleGET(_req: NextRequest, user: TeamUser) {
  if (user.role !== "admin") return NextResponse.json({ send_enabled: "0" });
  const result: Record<string, string> = {};
  for (const k of KEYS) {
    result[k] = getSetting(k) ?? "";
  }
  return NextResponse.json(result);
}

async function handlePOST(req: NextRequest) {
  const body = (await req.json()) as Record<string, string>;
  for (const k of KEYS) {
    if (k in body) {
      setSetting(k, String(body[k] ?? ""));
    }
  }
  return NextResponse.json({ ok: true });
}
