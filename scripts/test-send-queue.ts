// 승인 대기열 검사 — 임시 데이터 폴더에서만 돈다 (실DB·실발송 없음, 가짜 문구만)
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, statSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { NextRequest } from "next/server";

async function main() {
  process.env.KAKAOGUI_DATA_DIR = mkdtempSync(path.join(os.tmpdir(), "ss021-send-queue-"));
  process.env.KAKAOGUI_DISABLE_WORKER = "1";
  process.env.KAKAOCLI_DB = "";
  const team = await import("../lib/team-store");
  const password = "Synthetic-only-Password-42";
  const invite = team.createTeamUser({ username: "owner", displayName: "관리자", role: "admin" }, null, true);
  const admin = await team.activateAccount(invite.token, password);
  const viewerInvite = team.createTeamUser({ username: "viewer", displayName: "담당자", role: "viewer" }, admin.id);
  const viewer = await team.activateAccount(viewerInvite.token, password);
  const adminToken = team.createSession(admin.id), viewerToken = team.createSession(viewer.id);
  const q = await import("../lib/send-queue");
  const store = await import("../lib/store");
  const agent = await import("../app/api/integration/send-queue/route");
  const adminRoute = await import("../app/api/send-queue/route");

  const agentReq = (method: string, token: string | null, body?: unknown, query = "") =>
    new NextRequest(`http://localhost:3143/api/integration/send-queue${query}`, {
      method,
      headers: { "content-type": "application/json", ...(token ? { authorization: `Bearer ${token}` } : {}) },
      ...(body ? { body: JSON.stringify(body) } : {}),
    });
  const adminReq = (method: string, session: string | null, body?: unknown, origin = "http://localhost:3143") =>
    new NextRequest("http://localhost:3143/api/send-queue", {
      method,
      headers: { host: "localhost:3143", origin, "content-type": "application/json", ...(session ? { cookie: `${team.SESSION_COOKIE}=${session}` } : {}) },
      ...(body ? { body: JSON.stringify(body) } : {}),
    });

  // 토큰 발급 전: 입구는 없는 척
  assert.equal((await agent.POST(agentReq("POST", "x".repeat(43), { chatId: "1", text: "가" }))).status, 404);

  // 관리자 화면만 발급·목록. 뷰어·로그인 없음·다른 출처는 막힌다
  assert.equal((await adminRoute.GET(adminReq("GET", null))).status, 401);
  assert.equal((await adminRoute.GET(adminReq("GET", viewerToken))).status, 403);
  assert.equal((await adminRoute.POST(adminReq("POST", adminToken, { action: "issue-token" }, "http://elsewhere.test"))).status, 403);
  const issued = await adminRoute.POST(adminReq("POST", adminToken, { action: "issue-token" }));
  assert.equal(issued.status, 200);
  const token = readFileSync(q.tokenFilePath(), "utf8").trim();
  assert.ok(token.length >= 40);
  assert.equal(statSync(q.tokenFilePath()).mode & 0o777, 0o600, "토큰 파일은 소유자만 읽는다");

  // 입구: 틀린 토큰 401, 숫자 아닌 방 400, 카카오 방을 확인 못 하면 안 올라간다
  assert.equal((await agent.POST(agentReq("POST", "y".repeat(token.length), { chatId: "1", text: "가" }))).status, 401);
  assert.equal((await agent.POST(agentReq("POST", token, { chatId: "manual_x", text: "가" }))).status, 400);
  assert.ok([404, 503].includes((await agent.POST(agentReq("POST", token, { chatId: "123", text: "가" }))).status));
  assert.equal(q.pendingCount(), 0);
  // 토큰으로는 승인 경로에 못 닿는다 (쿠키 없음 → 401)
  const sneaky = new NextRequest("http://localhost:3143/api/send-queue", {
    method: "POST",
    headers: { host: "localhost:3143", origin: "http://localhost:3143", "content-type": "application/json", authorization: `Bearer ${token}` },
    body: JSON.stringify({ action: "send", id: 1, confirmed: true }),
  });
  assert.equal((await adminRoute.POST(sneaky)).status, 401);

  // 대기열 로직 (방 확인은 실카카오가 필요해 lib 로 직접)
  const a = q.enqueue({ chatId: "111", roomName: "가 방", text: "  가나다\r\n라  ", source: "test" });
  assert.ok(a.ok && !a.duplicate);
  const dup = q.enqueue({ chatId: "111", roomName: "가 방", text: "가나다\n라", source: "test" });
  assert.ok(dup.ok && dup.duplicate && a.ok && dup.item.id === a.item.id, "같은 방·같은 문구는 한 건");
  assert.equal(q.enqueue({ chatId: "111", roomName: "가", text: " ", source: "" }).ok, false);
  assert.equal(q.enqueue({ chatId: "111", roomName: "가", text: "가".repeat(q.MAX_TEXT + 1), source: "" }).ok, false);
  q.enqueue({ chatId: "111", roomName: "가 방", text: "나", source: "test" });
  q.enqueue({ chatId: "111", roomName: "가 방", text: "다", source: "test" });
  const over = q.enqueue({ chatId: "111", roomName: "가 방", text: "라", source: "test" });
  assert.ok(!over.ok && over.status === 429, "방별 상한");
  for (let i = 0; i < q.MAX_PENDING_TOTAL; i++) q.enqueue({ chatId: String(200 + i), roomName: "나", text: "가", source: "" });
  const full = q.enqueue({ chatId: "999", roomName: "나", text: "가", source: "" });
  assert.ok(!full.ok && full.status === 429, "전체 상한");

  // 상태 보기 (토큰)
  const id = a.ok ? a.item.id : 0;
  const status = await agent.GET(agentReq("GET", token, undefined, `?id=${id}`)).then((r) => r.json());
  assert.equal(status.status, "pending");
  assert.equal(status.text, undefined, "상태 보기에 본문은 안 준다");

  // 관리자 목록에 해시 포함
  const list = await adminRoute.GET(adminReq("GET", adminToken)).then((r) => r.json());
  const row = list.open.find((x: { id: number }) => x.id === id);
  assert.equal(row.textHash, q.textHash("가나다\n라"));
  assert.equal(list.tokenIssued, true);

  // 보내기: 확인 없음 400, 해시 다름 409, 발송 꺼짐 403 (대기 유지)
  assert.equal((await adminRoute.POST(adminReq("POST", adminToken, { action: "send", id, shownHash: row.textHash }))).status, 400);
  assert.equal((await adminRoute.POST(adminReq("POST", adminToken, { action: "send", id, shownHash: "x", confirmed: true }))).status, 409);
  store.setSetting("send_enabled", "0");
  assert.equal((await adminRoute.POST(adminReq("POST", adminToken, { action: "send", id, shownHash: row.textHash, confirmed: true }))).status, 403);
  assert.equal(q.getItem(id)?.status, "pending");

  // 동시에 두 번 잡아도 한 번만
  assert.equal(q.claimForSend(id), true);
  assert.equal(q.claimForSend(id), false);
  q.markFailed(id, "가");
  assert.equal(q.claimForSend(id), false, "실패는 자동으로 다시 잡지 않는다");

  // 버리기
  assert.equal((await adminRoute.POST(adminReq("POST", adminToken, { action: "discard", id }))).status, 200);
  assert.equal((await adminRoute.POST(adminReq("POST", adminToken, { action: "discard", id }))).status, 409);
  assert.equal(q.getItem(id)?.status, "discarded");

  // 재발급하면 이전 토큰은 무효
  await adminRoute.POST(adminReq("POST", adminToken, { action: "issue-token" }));
  assert.equal((await agent.GET(agentReq("GET", token, undefined, `?id=${id}`))).status, 401);

  console.log("send-queue 검사 통과");
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
