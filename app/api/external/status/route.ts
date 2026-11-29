import { withTeamApi } from "@/lib/team-auth";
export const GET = withTeamApi(handleGET, "admin");
// 레이더 병행 관찰용 상태: 수집기 heartbeat·source_error + 인박스 external_* 채널별 건수.
// 관리자 전용 (비관리자는 withTeamApi 가 403). ★ 건수·상태만 — 제목·본문은 돌려주지 않는다
import { NextResponse } from "next/server";
import { readCollectorStatus } from "@/lib/external-import";
import {
  countExternalSince,
  countOpenExternalThreads,
  getSetting,
} from "@/lib/store";

export const dynamic = "force-dynamic";

/** 수집기는 3초마다 heartbeat 를 쓴다. 이보다 오래 멈춰 있으면 멈춘 것으로 본다 */
const HEARTBEAT_STALE_SEC = 30;

async function handleGET() {
  const now = new Date();
  const collector = readCollectorStatus(now);
  const since24h = new Date(now.getTime() - 86_400_000).toISOString();
  const since7d = new Date(now.getTime() - 7 * 86_400_000).toISOString();

  return NextResponse.json({
    now: now.toISOString(),
    collector: {
      ...collector,
      alive:
        collector.heartbeatAgeSec !== null &&
        collector.heartbeatAgeSec <= HEARTBEAT_STALE_SEC,
    },
    inbox: {
      last24h: countExternalSince(since24h),
      last7d: countExternalSince(since7d),
      openThreads: countOpenExternalThreads(),
    },
    externalNotifyEnabled: getSetting("external_notify_enabled") === "1",
  });
}
