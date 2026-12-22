import { withTeamApi } from "@/lib/team-auth";
export const GET = withTeamApi(handleGET, "chat");
// 특정 채팅의 메시지 조회 (10명 이하: SQLite 캐시 + kakaocli 동기화)
import { after, NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { enrichCachedMessages, listMessages } from "@/lib/kakaocli";
import { backfillMessages, isBackfillPending } from "@/lib/message-backfill";
import { normalizeKakaoEvents } from "@/lib/kakao-events";
import { getRefreshJob, startRefreshJob, waitForRefresh } from "@/lib/refresh-job";
import type { Message } from "@/lib/types";
import {
  getCachedMessageCount,
  getCachedMessageContext,
  getCachedMessagePage,
  getCachedMessages,
  markSmsRead,
  upsertMessages,
} from "@/lib/store";
import type { MessageCursor, MessagePage } from "@/lib/types";

export const dynamic = "force-dynamic";

const DEFAULT_PAGE_SIZE = 300;

function parsePageOptions(req: NextRequest): {
  paginated: boolean;
  limit: number;
  before: MessageCursor | null;
} {
  const params = req.nextUrl.searchParams;
  const limitValue = Number.parseInt(params.get("limit") || "", 10);
  const limit = Number.isFinite(limitValue)
    ? Math.max(50, Math.min(limitValue, 500))
    : DEFAULT_PAGE_SIZE;
  const beforeTimestamp = params.get("beforeTimestamp");
  const beforeId = params.get("beforeId");
  return {
    paginated: params.get("paginated") === "1",
    limit,
    before: beforeTimestamp && beforeId
      ? { timestamp: beforeTimestamp, id: beforeId }
      : null,
  };
}

async function handleGET(req: NextRequest) {
  const chatId = req.nextUrl.searchParams.get("chatId");
  if (!chatId) {
    return NextResponse.json(
      { error: "chatId 쿼리 파라미터가 필요함" },
      { status: 400 },
    );
  }
  const { paginated, limit, before } = parsePageOptions(req);
  const shouldSync = req.nextUrl.searchParams.get("sync") !== "0";
  const aroundMessageId = req.nextUrl.searchParams.get("aroundMessageId");

  if (aroundMessageId) {
    const radiusValue = Number.parseInt(
      req.nextUrl.searchParams.get("radius") || "",
      10,
    );
    const radius = Number.isFinite(radiusValue) ? radiusValue : 60;
    const context = getCachedMessageContext(chatId, aroundMessageId, radius);
    if (context.length === 0) {
      return NextResponse.json(
        { error: "검색한 메시지를 찾을 수 없음" },
        { status: 404 },
      );
    }
    return NextResponse.json({
      messages: normalizeKakaoEvents(context),
      targetId: aroundMessageId,
      total: getCachedMessageCount(chatId),
    });
  }

  // manual chat은 kakaocli 호출 없이 캐시만 반환
  if (chatId.startsWith("manual_")) {
    // 문자 방의 최신 쪽을 열면 읽음 처리 (이전 대화 더 불러오기는 제외)
    if ((chatId.startsWith("manual_sms_") || chatId.startsWith("manual_mail_") || chatId.startsWith("manual_tg_") || chatId.startsWith("manual_kmong_")) && !before) markSmsRead(chatId);
    if (paginated) {
      return NextResponse.json(getCachedMessagePage(chatId, { before, limit }));
    }
    return NextResponse.json(getCachedMessages(chatId));
  }

  const memberCount = parseInt(
    req.nextUrl.searchParams.get("memberCount") || "0",
    10,
  );
  const shouldCache = memberCount > 0 && memberCount <= 10;

  if (paginated && !before) {
    const key = `messages:${chatId}:${shouldCache}`;
    const hasCache = shouldCache && getCachedMessageCount(chatId) > 0;
    const existing = getRefreshJob<Message[]>(key);
    const ownsJob = shouldSync && !existing?.pending;
    const job = shouldSync ? startRefreshJob(key, async () => {
      const fresh = await listMessages(chatId, "3d", 1000, true);
      if (shouldCache) upsertMessages(fresh);
      return fresh;
    }) : getRefreshJob<Message[]>(key);
    if (job?.pending) {
      after(async () => {
        await job.promise;
        if (!job.failed && shouldCache && ownsJob) {
          if (!hasCache) await backfillMessages(chatId);
          upsertMessages(await enrichCachedMessages(chatId, getCachedMessagePage(chatId, { limit }).messages));
        }
      });
      // 저장된 대화는 즉시 반환하고 syncPending 폴링으로 최신 내용을 받는다.
      if (shouldSync && !hasCache) await waitForRefresh(job);
    }
    const fresh = job?.value ?? [];
    const page = shouldCache ? getCachedMessagePage(chatId, { limit })
      : { messages: fresh.slice(-limit), total: fresh.length, hasMore: false, nextCursor: null };
    return NextResponse.json({ ...page, messages: normalizeKakaoEvents(page.messages),
      deletedMessageIds: fresh.map((message) => message.deleted_message_id).filter((id): id is string => !!id),
      syncPending: job?.pending ?? false, syncFailed: job?.failed ?? false,
      historyPending: shouldCache && (isBackfillPending(chatId) || (ownsJob && !hasCache && !job?.failed)) } satisfies MessagePage);
  }

  if (shouldCache) {
    let historyPending = isBackfillPending(chatId);
    let fresh = [] as Awaited<ReturnType<typeof listMessages>>;
    let deletedMessageIds: string[] = [];
    // 과거 페이지는 SQLite에서만 읽는다. 최신 페이지에서만 카카오 원본과 동기화한다.
    if (!before && shouldSync) {
      const hasCache = getCachedMessageCount(chatId) > 0;
      fresh = await listMessages(
        chatId,
        "3d",
        1000,
      );
      deletedMessageIds = fresh
        .map((message) => message.deleted_message_id)
        .filter((id): id is string => !!id);
      upsertMessages(fresh);
      if (!hasCache) {
        historyPending = true;
        after(() => backfillMessages(chatId));
      }
    }

    if (paginated) {
      const page = getCachedMessagePage(chatId, { before, limit });
      const cachedMessages = normalizeKakaoEvents(page.messages);
      // 최신 메시지는 listMessages에서 이미 이름·첨부 보정 후 저장했다.
      // 캐시 페이지를 표시하기 위해 원본 DB를 다시 열지 않는다.
      const messages = cachedMessages;
      if (!before && shouldSync) {
        // 과거 첨부의 경로 보정도 응답을 막지 않고 다음 캐시 조회에 반영한다.
        after(async () => { upsertMessages(await enrichCachedMessages(chatId, cachedMessages)); });
      }
      const response: MessagePage = {
        ...page,
        messages,
        deletedMessageIds,
        historyPending,
      };
      return NextResponse.json(response);
    }

    // SQLite에 누적된 전체 메시지 반환 (카카오 DB 불필요)
    const cached = getCachedMessages(chatId);
    const freshById = new Map(fresh.map((m) => [m.id, m]));
    const senderNames = new Map(
      fresh
        .filter((m) => m.sender_name)
        .map((m) => [m.sender_id, m.sender_name as string]),
    );
    return NextResponse.json(
      normalizeKakaoEvents(cached).map((m) => {
        const f = freshById.get(m.id);
        return {
          ...m,
          sender_name: f?.sender_name ?? senderNames.get(m.sender_id),
          localFilePath: f?.localFilePath ?? m.localFilePath,
          attachment: f?.attachment ?? m.attachment,
          reply: f?.reply ?? m.reply,
          is_edited: f?.is_edited ?? m.is_edited,
        };
      }),
    );
  }

  // 10명 초과: 캐시 없이 직접 조회
  const messages = await listMessages(chatId, "3d", 1000);
  if (paginated) {
    const pageMessages = messages.slice(-limit);
    const response: MessagePage = {
      messages: pageMessages,
      hasMore: false,
      nextCursor: null,
      total: messages.length,
    };
    return NextResponse.json(response);
  }
  return NextResponse.json(messages);
}
