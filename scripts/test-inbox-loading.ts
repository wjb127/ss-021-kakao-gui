import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";
import ts from "typescript";
import * as refreshJobs from "../lib/refresh-job";

// 원본 카카오 DB를 건드리지 않고 실제 라우트의 빠른 경로를 검증한다.
function loadRoute(file: string, dependencies: Record<string, unknown>) {
  const exports: Record<string, (req: unknown) => Promise<Response>> = {};
  const js = ts.transpileModule(readFileSync(file, "utf8"), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
  }).outputText;
  vm.runInNewContext(js, {
    exports,
    require: (name: string) => {
      if (name === "@/lib/team-auth") return { withTeamApi: (handler: (req: unknown, user: unknown) => unknown) => (req: unknown) => handler(req, { role: "admin", active: true }) };
      if (name === "@/lib/team-store") return { canReadChat: () => true };
      if (name === "@/lib/refresh-job") return refreshJobs;
      assert.ok(name in dependencies, `예상하지 않은 의존성: ${name}`);
      return dependencies[name];
    },
    console,
    performance,
  });
  return exports.GET;
}
const request = (query: string) => ({ nextUrl: new URL(`http://localhost/api?${query}`) });
const deferred: Array<() => Promise<void>> = [];
const next = {
  NextResponse: { json: (data: unknown, init?: ResponseInit) => Response.json(data, init) },
  after: (fn: () => Promise<void>) => deferred.push(fn),
};
let sourceCalls = 0;
let sourceError = false;
let slowSource: Promise<void> | null = null;
const room = { id: "123", display_name: "대화", member_count: 2 };
const chats = loadRoute("app/api/chats/route.ts", {
  "next/server": next,
  "@/lib/board-store": { getBoardStates: () => new Map() },
  "@/lib/kakaocli": {
    getChatSnapshot: () => [room],
    listChats: async () => { sourceCalls++; if (slowSource) await slowSource; if (sourceError) throw new Error("원본 조회 실패"); return [room]; },
  },
  "@/lib/store": { getCategories: async () => ({}), getManualChats: () => [], getLastMessagePreviews: () => new Map() },
});

async function main() {
assert.equal((await chats(request(""))).headers.get("X-Chat-Snapshot"), "1");
assert.equal(sourceCalls, 1, "저장된 목록 반환과 함께 백그라운드 갱신을 시작한다");
await refreshJobs.getRefreshJob("chats:0")?.promise;
await chats(request(""));
assert.equal(sourceCalls, 1, "짧은 시간의 자동 갱신은 완료된 조회를 재사용한다");
await chats(request("fresh=1"));
assert.equal(sourceCalls, 2, "수동 갱신은 원본을 다시 조회해야 한다");
await refreshJobs.getRefreshJob("chats:0")?.promise;
let releaseSource!: () => void;
slowSource = new Promise<void>((resolve) => { releaseSource = resolve; });
const began = performance.now();
const slowResponse = await chats(request("fresh=1"));
assert.ok(performance.now() - began < 100, "캐시가 있으면 원본 지연을 기다리지 않는다");
assert.equal(slowResponse.headers.get("X-Refresh-Pending"), "1");
assert.equal((await slowResponse.json())[0].id, room.id);
releaseSource();
await refreshJobs.getRefreshJob("chats:0")?.promise;
slowSource = null;
sourceError = true;
await chats(request("fresh=1"));
await refreshJobs.getRefreshJob("chats:0")?.promise;
const failedPoll = await chats(request("poll=1"));
assert.equal(failedPoll.headers.get("X-Refresh-Failed"), "1");
assert.equal((await failedPoll.json())[0].id, room.id, "원본 실패에도 저장된 방을 유지한다");

let count = 10;
let sourceWindow = "";
let backfills = 0;
let enrichments = 0;
let slowMessages: Promise<void> | null = null;
const page = { messages: [], total: 10, hasMore: false, nextCursor: null };
const messages = loadRoute("app/api/messages/route.ts", {
  "next/server": next,
  "@/lib/kakaocli": {
    listMessages: async (_id: string, since: string) => { sourceWindow = since; if (slowMessages) await slowMessages; return []; },
    enrichCachedMessages: async () => { enrichments++; return []; },
  },
  "@/lib/message-backfill": {
    backfillMessages: async () => { backfills++; },
    isBackfillPending: () => false,
  },
  "@/lib/kakao-events": { normalizeKakaoEvents: (value: unknown) => value },
  "@/lib/store": {
    getCachedMessageContext: (_chatId: string, id: string) => id === "quoted" ? [{ id: "quoted", type: "text" }] : [],
    getCachedMessageCount: () => count,
    getCachedMessagePage: () => page,
    upsertMessages: () => {},
  },
});
const quoted = await messages(request("chatId=123&aroundMessageId=quoted&sync=0"));
assert.equal(quoted.status, 200);
assert.equal((await quoted.json()).targetId, "quoted");
assert.equal((await messages(request("chatId=123&aroundMessageId=missing&sync=0"))).status, 404);
assert.equal(sourceWindow, "", "원문 위치 조회는 저장된 대화에서 찾아야 한다");
await messages(request("chatId=123&memberCount=2&paginated=1&sync=0"));
assert.equal(sourceWindow, "", "캐시 조회에서 원본을 호출하면 안 된다");
await messages(request("chatId=123&memberCount=2&paginated=1&beforeTimestamp=2026-01-01&beforeId=1"));
assert.equal(sourceWindow, "", "과거 페이지에서 원본을 호출하면 안 된다");
assert.equal(enrichments, 0);
count = 0;
await messages(request("chatId=123&memberCount=2&paginated=1"));
assert.equal(sourceWindow, "3d");
assert.equal(backfills, 0, "과거 보충은 최신 응답 이후 실행해야 한다");
assert.equal(enrichments, 0, "첨부 보정은 최신 응답을 지연시키면 안 된다");
for (const fn of deferred) await fn();
assert.equal(backfills, 1);
assert.equal(enrichments, 1);
count = 10;
let releaseMessages!: () => void;
slowMessages = new Promise<void>((resolve) => { releaseMessages = resolve; });
const messageBegan = performance.now();
const cachedResponse = await messages(request("chatId=slow-cached&memberCount=2&paginated=1"));
assert.ok(performance.now() - messageBegan < 100, "캐시된 대화는 느린 원본 동기화를 기다리지 않는다");
const cachedBody = await cachedResponse.json();
assert.equal(cachedBody.total, 10);
assert.equal(cachedBody.syncPending, true, "백그라운드 동기화를 계속 폴링해야 한다");
releaseMessages();
await refreshJobs.getRefreshJob("messages:slow-cached:true")?.promise;
assert.equal((await (await messages(request("chatId=slow-cached&memberCount=2&paginated=1&sync=0"))).json()).syncPending, false);
console.log("PASS: 목록 즉시 응답, 원본 갱신, 캐시 페이지, 최근 3일 우선, 과거·첨부 후처리");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
