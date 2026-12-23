# 크몽 수집기: ego lite(사용자 로그인 세션이 있는 브라우저)로 크몽 메시지함 API 를 조회해 ~/.kakaocli/kmong.db 에 쌓는다.
# LaunchAgent(com.kakao-gui.kmong)가 1분마다 깨운다. 실제 조회는 아래 둘 중 하나일 때만 한다 (크몽에 요청을 적게 보내려고)
#   1) 맥 알림 수집기(collector.db events)에 새 크몽 알림이 들어왔을 때
#   2) 마지막 조회 뒤 5분이 지났을 때 (알림을 놓친 경우, 내가 크몽에서 보낸 답장 대비. 목록 1쪽 GET 한 번)
#   3) 전체 대화 메우기가 아직 안 끝났을 때 (실행마다 정해진 시간만큼 나눠서, 최신 대화부터)
# 서버(lib/kmong-import.ts)가 이 DB 를 읽기 전용으로 가져가 manual_kmong_<대화번호> 방에 넣는다.
#
# 안전 규칙
# - 조회(GET)만 한다. 허용 주소: /api/v5/inbox-groups?page=N, /api/v5/inbox-groups/<번호>/messages?page=N
#   (같은 화면 코드에 대화 삭제·메시지 보내기·읽음 처리(PUT .../read) 주소가 있다. 절대 부르지 않는다)
# - 크몽 메시지함 화면은 열지 않는다 (대화가 자동으로 열려 읽음 처리될 수 있음). 빈 페이지(robots.txt)에서 조회한다
# - 안읽음 대화: 원문 조회가 읽음 처리를 하는지 처음 한 번 확인한다 (meta read_safe)
#     안읽음이 유지되면 read_safe=1 → 이후 바로 가져온다
#     안읽음이 풀리면 read_safe=0 → 안읽음 대화는 사용자가 크몽에서 읽은 뒤에만 가져온다
# ★ 메시지 내용·고객 이름은 표준 출력·오류에 찍지 않는다 (LaunchAgent 로그 파일에 남는다)
#
# 로그인이 풀렸을 때(401)
# - 30분에 한 번, 크몽 로그인 화면의 "카카오" 버튼만 눌러 본다 (ego lite 에 카카오 로그인이 살아 있으면 바로 돌아온다)
#   카카오 쪽에서 비밀번호·동의·계정 선택을 물으면 아무것도 누르지 않고 멈춘다 (비밀번호는 절대 넣지 않는다)
# - 그래도 안 되면 텔레그램으로 한 번 알린다. 다시 연결되면 한 번 더 알린다
import json
import os
import urllib.parse
import urllib.request
import sqlite3
import subprocess
import sys
import time
from datetime import datetime

HOME = os.path.expanduser("~")
DB_PATH = os.environ.get("KMONG_COLLECTOR_DB", os.path.join(HOME, ".kakaocli", "kmong.db"))
EVENTS_DB = os.path.join(HOME, ".kakaocli", "collector.db")
EGO = os.environ.get("EGO_BROWSER", os.path.join(HOME, ".local", "bin", "ego-browser"))
FALLBACK_SEC = 5 * 60
# 한 번 실행에서 전체 메우기에 쓰는 시간 (ego 실행 제한 RUN_TIMEOUT_SEC 보다 넉넉히 짧게)
BACKFILL_BUDGET_MS = 150 * 1000
# 한 번 실행에서 전체 메우기로 받는 메시지 상한 (결과가 1MB 를 넘으면 ego 출력이 잘렸다)
BACKFILL_MAX_MESSAGES = 3000
RUN_TIMEOUT_SEC = 240
APP_DB = os.path.join(HOME, ".kakaocli", "kakao-gui.db")
# 자동 카카오 로그인 시도 간격 (실패해도 크몽·카카오를 자꾸 두드리지 않게)
LOGIN_RETRY_SEC = 30 * 60


def log(msg: str) -> None:
    print(f"{datetime.now().strftime('%m-%d %H:%M:%S')} {msg}", flush=True)


def open_db() -> sqlite3.Connection:
    os.umask(0o077)
    db = sqlite3.connect(DB_PATH, timeout=5)
    db.execute("PRAGMA journal_mode=WAL")
    db.executescript(
        """
        CREATE TABLE IF NOT EXISTS km_messages (
          seq         INTEGER NOT NULL,              -- 넣을 때마다 커지는 번호 (서버 가져오기 커서)
          group_id    TEXT NOT NULL,                 -- 크몽 대화번호 (inbox_group_id)
          mid         INTEGER NOT NULL,              -- 크몽 메시지 번호 (MID)
          partner     TEXT,                          -- 상대 크몽 닉네임
          is_mine     INTEGER NOT NULL DEFAULT 0,
          text        TEXT,
          files       TEXT,                          -- 첨부 파일 이름 JSON 배열
          action      TEXT,                          -- MESSAGE | REQUEST | RELATED_ORDER | ...
          at          TEXT NOT NULL,                 -- 보낸 시각 ISO (+09:00, 분 단위)
          PRIMARY KEY (group_id, mid)
        );
        CREATE INDEX IF NOT EXISTS km_messages_seq ON km_messages(seq);
        CREATE TABLE IF NOT EXISTS km_groups (
          group_id    TEXT PRIMARY KEY,
          partner     TEXT,
          last_at     TEXT,                          -- 목록의 created_at (마지막 메시지 시각, UTC)
          is_unread   INTEGER NOT NULL DEFAULT 0,
          synced_at   TEXT                           -- 원문을 가져온 기준 last_at (같으면 다시 안 가져옴)
        );
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
        """
    )
    cols = [r[1] for r in db.execute("PRAGMA table_info(km_groups)")]
    if "full_done" not in cols:
        # 대화 처음부터 끝까지 다 가져왔나 (1 이면 이후엔 새 메시지만)
        db.execute("ALTER TABLE km_groups ADD COLUMN full_done INTEGER NOT NULL DEFAULT 0")
        db.commit()
    return db


def get_meta(db, key, default=""):
    row = db.execute("SELECT value FROM meta WHERE key = ?", (key,)).fetchone()
    return row[0] if row and row[0] is not None else default


def set_meta(db, key, value):
    db.execute("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", (key, str(value)))
    db.commit()


def latest_kmong_event() -> int:
    """맥 알림 수집기에 쌓인 크몽 알림의 마지막 번호 (없으면 0)"""
    if not os.path.exists(EVENTS_DB):
        return 0
    try:
        con = sqlite3.connect(f"file:{EVENTS_DB}?mode=ro", uri=True, timeout=5)
        try:
            row = con.execute("SELECT MAX(id) FROM events WHERE channel = 'kmong'").fetchone()
        finally:
            con.close()
        return int(row[0] or 0)
    except sqlite3.Error as e:
        log(f"알림 DB 읽기 실패: {type(e).__name__}")
        return 0


# ego lite 안에서 도는 스크립트. INPUT 자리에 JSON 을 넣는다. 결과는 KMONG_JSON: 한 줄로 낸다
EGO_SCRIPT = r"""
const INPUT = __INPUT__;
const ALLOWED = [/^\/api\/v5\/inbox-groups\?page=\d+$/, /^\/api\/v5\/inbox-groups\/\d+\/messages\?page=\d+$/];
const out = { groups: [], readSafe: INPUT.readSafe, error: "" };
const task = await taskSpace("크몽 인박스 수집");
let slow = false; // 전체 메우기 중이면 요청 간격을 늘린다
let msgCount = 0; // 이번 실행에서 받은 메시지 수 (결과 출력이 너무 커지지 않게 메우기를 끊는다)
try {
  const page = task.page("p1");
  await page.goto("https://kmong.com/robots.txt");
  async function get(path) {
    if (!ALLOWED.some((re) => re.test(path))) throw new Error("허용 안 된 주소");
    await new Promise((r) => setTimeout(r, slow ? 800 : 300)); // 크몽에 몰아서 보내지 않게 (전체 메우기는 더 천천히)
    const r = await page.fetch(path, { method: "GET", timeout: 15000 });
    if (r.status === 401) { const e = new Error("unauthorized"); e.code = "unauthorized"; throw e; }
    if (!r.ok) throw new Error(`HTTP ${r.status}`); // 403·429 = 크몽이 막음 (로그인 풀림과 구분)
    try { return JSON.parse(r.body); } catch { throw new Error(`HTTP ${r.status} JSON 아님`); }
  }
  const started = Date.now();
  const kst = (s) => {
    const m = /^(\d{2})\.(\d{2})\.(\d{2}) (\d{2}):(\d{2})$/.exec(String(s || ""));
    return m ? `20${m[1]}-${m[2]}-${m[3]}T${m[4]}:${m[5]}:00+09:00` : null;
  };
  const toMsg = (m) => ({ mid: m.MID, mine: !!m.is_mine, text: m.message || "", action: m.action || "", files: (m.files || []).map((f) => f.file_name || "파일"), at: kst(m.sent_at) });
  // 새 메시지만: 첫 쪽(최신)부터 이미 가진 MID 가 나올 때까지
  async function fetchNew(gid, knownMid) {
    const msgs = [];
    for (let p = 1; p <= 10; p++) {
      const j = await get(`/api/v5/inbox-groups/${gid}/messages?page=${p}`);
      const rows = j.messages || [];
      for (const m of rows) if (m.MID > knownMid && kst(m.sent_at)) msgs.push(toMsg(m));
      if (!rows.length || p >= (j.last_page || 1) || rows[0].MID <= knownMid) break;
    }
    return msgs;
  }
  // 대화 전체: 마지막 쪽까지 (중복은 수집기 DB 의 (대화, MID) 키가 막는다)
  async function fetchAll(gid) {
    const msgs = [];
    for (let p = 1; p <= 60; p++) {
      const j = await get(`/api/v5/inbox-groups/${gid}/messages?page=${p}`);
      const rows = j.messages || [];
      for (const m of rows) if (kst(m.sent_at)) msgs.push(toMsg(m));
      if (!rows.length || p >= (j.last_page || 1)) break;
    }
    return msgs;
  }
  const done = new Set();
  // 대화 하나 처리. 바뀐 게 없으면 건너뛴다
  async function handle(g) {
    const gid = String(g.inbox_group_id);
    if (done.has(gid)) return;
    done.add(gid);
    const known = INPUT.known[gid] || { lastAt: "", synced: "", mid: 0, full: false };
    const item = { gid, partner: g.partner?.username || "", lastAt: g.created_at, unread: !!g.is_unread, messages: null, full: false };
    out.groups.push(item);
    if (known.full && known.synced === g.created_at) return;
    if (g.is_unread && out.readSafe === "0") return;
    // 처음 받는 대화(전체 조회)는 이번 실행 상한을 넘으면 다음 실행으로 미룬다. 새 메시지만 받는 대화는 늘 받는다
    if (!known.full && msgCount >= INPUT.maxMessages) return;
    const fetch = () => (known.full ? fetchNew(gid, known.mid) : fetchAll(gid));
    if (g.is_unread && out.readSafe === "") {
      // 처음 만난 안읽음 대화: 원문 조회 뒤 안읽음이 유지되는지 확인
      item.messages = await fetch();
      item.full = true;
      const again = (await get("/api/v5/inbox-groups?page=1")).inbox_groups || [];
      const after = again.find((x) => String(x.inbox_group_id) === gid);
      out.readSafe = after && after.is_unread ? "1" : "0";
      return;
    }
    item.messages = await fetch();
    msgCount += item.messages.length;
    item.full = true; // 전체를 가져왔거나, 이미 전체가 있는 대화에 새 메시지를 붙였다
  }
  // 1) 최근 대화: 1쪽부터, 바뀐 대화가 하나도 없는 쪽이 나오면 멈춘다 (최대 5쪽.
  //    맥이 잠들었거나 로그인이 풀렸다 돌아와 15개보다 많이 밀려도 놓치지 않게)
  for (let p = 1; p <= 5; p++) {
    const j = await get(`/api/v5/inbox-groups?page=${p}`);
    const rows = j.inbox_groups || [];
    let changed = false;
    for (const g of rows) {
      const k = INPUT.known[String(g.inbox_group_id)];
      if (!k || k.synced !== g.created_at) changed = true;
      await handle(g);
    }
    if (!changed || !rows.length || p >= (j.last_page || 1)) break;
  }
  // 2) 전체 메우기: 지난번 멈춘 쪽부터 시간 안에서만. 다 돌면 0
  out.backfillPage = INPUT.backfillPage;
  slow = true;
  const over = () => Date.now() - started >= INPUT.budgetMs || msgCount >= INPUT.maxMessages;
  while (out.backfillPage > 0 && !over()) {
    const j = await get(`/api/v5/inbox-groups?page=${out.backfillPage}`);
    const rows = j.inbox_groups || [];
    let finished = true;
    for (const g of rows) {
      if (over()) { finished = false; break; }
      await handle(g);
    }
    if (!finished) break; // 같은 쪽을 다음 실행에 다시 (끝낸 대화는 건너뜀)
    out.backfillPage = !rows.length || out.backfillPage >= (j.last_page || 1) ? 0 : out.backfillPage + 1;
  }
} catch (e) {
  out.error = e.code === "unauthorized" ? "unauthorized" : String(e.message || e).slice(0, 80);
  if (out.error === "unauthorized" && INPUT.tryLogin) out.login = await tryKakaoLogin();
} finally {
  await task.finish({ keep: [] });
}
// 로그인 풀림: 크몽 로그인 화면의 "카카오" 버튼만 누른다. 카카오 화면에서는 아무것도 누르지 않는다
async function tryKakaoLogin() {
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  try {
    const lp = task.page("p1");
    await lp.goto("https://kmong.com/login");
    await sleep(4000);
    const box = await lp.evaluate(() => {
      const el = [...document.querySelectorAll("a,button")].find((e) =>
        /카카오/.test((e.innerText || "") + (e.getAttribute("aria-label") || "") + [...e.querySelectorAll("img")].map((i) => i.alt || "").join("")));
      if (!el) return null;
      el.scrollIntoView({ block: "center" });
      const r = el.getBoundingClientRect();
      return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
    });
    if (!box) return "카카오 버튼 없음";
    await lp.mouse.click(box.x, box.y, { label: "카카오로 로그인" });
    for (let i = 0; i < 12; i++) {
      await sleep(2500);
      const loc = await lp.evaluate(() => location.hostname + location.pathname);
      if (/(^|\.)kmong\.com\//.test(loc) && !/\/login/.test(loc)) {
        const r = await lp.fetch("/api/v5/inbox-groups?page=1", { method: "GET", timeout: 15000 });
        return r.status === 200 ? "ok" : `로그인 뒤에도 HTTP ${r.status}`;
      }
    }
    const loc = await lp.evaluate(() => location.hostname);
    return /kakao/.test(loc) ? "카카오 화면에서 멈춤 (비밀번호·동의 필요)" : "로그인 화면에서 안 넘어감";
  } catch (e) {
    return "시도 중 오류: " + String(e.message || e).slice(0, 60);
  }
}
// 대화마다 한 줄씩 낸다 (한 줄이 너무 길면 ego 출력에서 잘린다)
for (const g of out.groups) console.log("KMONG_G:" + JSON.stringify(g));
console.log("KMONG_JSON:" + JSON.stringify({ ...out, groups: undefined, groupCount: out.groups.length }));
"""


def run_ego(payload: dict) -> dict:
    script = EGO_SCRIPT.replace("__INPUT__", json.dumps(payload))
    env = dict(os.environ)
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + env.get("PATH", "")
    p = subprocess.run([EGO, "nodejs"], input=script, capture_output=True, text=True, timeout=RUN_TIMEOUT_SEC, env=env)
    # ego 는 스크립트의 console.log 를 오류 출력(stderr)으로 낸다 → 두 출력 모두에서 찾는다
    groups = []
    # splitlines() 는 U+2028·U+0085 같은 문자에서도 줄을 끊어, 그런 글자가 든 메시지에서 JSON 이 깨진다 → \n 으로만 나눈다
    for line in (p.stdout + "\n" + p.stderr).split("\n"):
        line = line.rstrip("\r")
        if line.startswith("KMONG_G:"):
            groups.append(json.loads(line[len("KMONG_G:"):]))
        elif line.startswith("KMONG_JSON:"):
            res = json.loads(line[len("KMONG_JSON:"):])
            if res.get("groupCount", 0) != len(groups):
                raise RuntimeError(f"결과 줄 일부 누락 ({len(groups)}/{res.get('groupCount')})")
            res["groups"] = groups
            return res
    # 결과 줄이 없으면 ego 실행 자체가 실패. 출력에 대화 내용이 섞일 수 있어 종료 코드만 남긴다
    raise RuntimeError(f"ego 실행 실패 (exit {p.returncode}, 결과 줄 없음)")


def notify(text: str) -> None:
    """앱 설정의 텔레그램 봇으로 알린다. 토큰은 찍지 않는다"""
    try:
        app = sqlite3.connect(f"file:{APP_DB}?mode=ro", uri=True)
        conf = dict(app.execute("SELECT key, value FROM app_settings WHERE key IN ('telegram_bot_token','telegram_chat_id','telegram_enabled')"))
        app.close()
        if conf.get("telegram_enabled") != "1" or not conf.get("telegram_bot_token") or not conf.get("telegram_chat_id"):
            log("알림 생략: 텔레그램 설정 꺼짐")
            return
        data = urllib.parse.urlencode({"chat_id": conf["telegram_chat_id"], "text": text}).encode()
        req = urllib.request.Request(f"https://api.telegram.org/bot{conf['telegram_bot_token']}/sendMessage", data=data)
        with urllib.request.urlopen(req, timeout=15) as r:
            log(f"텔레그램 알림 보냄 (HTTP {r.status})")
    except Exception as e:
        log(f"텔레그램 알림 실패: {type(e).__name__}")


def main() -> int:
    os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
    db = open_db()
    now = time.time()
    event_id = latest_kmong_event()
    last_event = int(get_meta(db, "last_event_id", "0") or 0)
    last_run = float(get_meta(db, "last_run", "0") or 0)
    first_run = get_meta(db, "first_done", "") != "1"
    set_meta(db, "heartbeat", int(now))
    backfill_page = int(get_meta(db, "backfill_page", "1") or 0)
    recent = now - last_run < FALLBACK_SEC
    # 지난 조회가 오류였으면 5분 동안 다시 두드리지 않는다 (로그인 풀림·크몽 제한)
    if not first_run and recent and get_meta(db, "source_error", ""):
        return 0
    if not first_run and event_id <= last_event and recent and backfill_page == 0:
        return 0
    reason = "처음" if first_run else ("크몽 알림" if event_id > last_event else ("전체 메우기" if backfill_page else "5분 확인"))

    known = {}
    for gid, last_at, synced, full in db.execute("SELECT group_id, last_at, synced_at, full_done FROM km_groups"):
        known[gid] = {"lastAt": last_at or "", "synced": synced or "", "mid": 0, "full": bool(full)}
    for gid, mid in db.execute("SELECT group_id, MAX(mid) FROM km_messages GROUP BY group_id"):
        known.setdefault(gid, {"lastAt": "", "synced": "", "mid": 0, "full": False})["mid"] = int(mid or 0)

    login_try_at = float(get_meta(db, "login_try_at", "0") or 0)
    try_login = now - login_try_at >= LOGIN_RETRY_SEC  # ego 스크립트는 401 일 때만 시도한다
    try:
        res = run_ego({"tryLogin": try_login, "known": known, "readSafe": get_meta(db, "read_safe", ""), "backfillPage": backfill_page, "budgetMs": BACKFILL_BUDGET_MS, "maxMessages": BACKFILL_MAX_MESSAGES})
    except Exception as e:
        log(f"조회 실패: {type(e).__name__}: {str(e)[:120]}")
        set_meta(db, "source_error", "ego")
        set_meta(db, "last_run", int(now))
        return 1

    if res.get("error"):
        log(f"조회 에러: {res['error']}")
        set_meta(db, "source_error", res["error"])
        set_meta(db, "last_run", int(now))
        set_meta(db, "last_event_id", event_id)
        if res["error"] == "unauthorized":
            login = res.get("login")
            if login:
                set_meta(db, "login_try_at", int(now))
                log(f"자동 카카오 로그인: {login}")
            if login == "ok":
                set_meta(db, "last_run", 0)  # 다음 실행(1분 뒤)에서 바로 다시 조회
                return 0
            if get_meta(db, "logout_alerted", "") != "1":
                why = f" (자동 로그인: {login})" if login else ""
                notify(f"[크몽] ego lite 에서 크몽 로그인이 풀렸어{why}. ego lite 에서 크몽에 다시 로그인해 줘. 그동안 크몽 메시지가 인박스에 안 들어와.")
                set_meta(db, "logout_alerted", "1")
        return 1

    prev_safe = get_meta(db, "read_safe", "")
    if res.get("readSafe", "") != prev_safe:
        set_meta(db, "read_safe", res.get("readSafe", ""))
        log("읽음 시험: 원문 조회 뒤에도 안읽음 유지" if res.get("readSafe") == "1" else "읽음 시험: 원문 조회가 읽음 처리를 함 — 안읽음 대화는 읽은 뒤에만 가져옴")

    seq = (db.execute("SELECT COALESCE(MAX(seq), 0) FROM km_messages").fetchone()[0] or 0)
    added = 0
    fetched = 0
    with db:
        for g in res.get("groups", []):
            gid = g["gid"]
            synced = None
            if g.get("messages") is not None:
                fetched += 1
                synced = g["lastAt"]
                for m in g["messages"]:
                    seq += 1
                    cur = db.execute(
                        """INSERT OR IGNORE INTO km_messages (seq, group_id, mid, partner, is_mine, text, files, action, at)
                           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                        (seq, gid, m["mid"], g["partner"], 1 if m["mine"] else 0, m["text"], json.dumps(m["files"], ensure_ascii=False), m["action"], m["at"]),
                    )
                    added += cur.rowcount
            db.execute(
                """INSERT INTO km_groups (group_id, partner, last_at, is_unread, synced_at, full_done) VALUES (?, ?, ?, ?, ?, ?)
                   ON CONFLICT(group_id) DO UPDATE SET partner = excluded.partner, last_at = excluded.last_at,
                     is_unread = excluded.is_unread, synced_at = COALESCE(excluded.synced_at, km_groups.synced_at),
                     full_done = MAX(km_groups.full_done, excluded.full_done)""",
                (gid, g["partner"], g["lastAt"], 1 if g["unread"] else 0, synced, 1 if (synced and g.get("full")) else 0),
            )
    set_meta(db, "source_error", "")
    if get_meta(db, "logout_alerted", "") == "1":
        set_meta(db, "logout_alerted", "")
        notify("[크몽] 크몽 로그인이 다시 연결돼서 수집을 이어서 해.")
    set_meta(db, "last_run", int(now))
    set_meta(db, "last_ok", int(time.time()))
    set_meta(db, "backfill_page", int(res.get("backfillPage", backfill_page) or 0))
    set_meta(db, "last_event_id", event_id)
    set_meta(db, "first_done", "1")
    full = db.execute("SELECT COUNT(*) FROM km_groups WHERE full_done = 1").fetchone()[0]
    log(f"{reason}: 대화 {len(res.get('groups', []))}개 확인, {fetched}개 원문 조회, 새 메시지 {added}개 (전체 수집 끝난 대화 {full}개, 메우기 쪽 {res.get('backfillPage', backfill_page)})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
