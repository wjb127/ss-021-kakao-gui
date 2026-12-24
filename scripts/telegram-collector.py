# 텔레그램 수집기: 내 계정(MTProto, Telethon)으로 붙어 허용한 대화의 메시지를 ~/.kakaocli/telegram.db 에 쌓는다.
# LaunchAgent(com.kakao-gui.telegram)로 상주한다. 서버(lib/telegram-import.ts)가 이 DB 를 읽기 전용으로 가져간다.
# - 허용 목록: 인박스 DB(kakao-gui.db) app_settings 의 telegram_allow_chats (대화 id 쉼표 목록). 1분마다 다시 읽는다
# - 봇과의 대화는 허용 목록과 무관하게 버린다 (알림 봇 대화가 섞이면 수집↔알림이 서로를 부른다)
# - 읽기만 한다: 보내기·읽음 표시(messages.readHistory) 호출은 하지 않는다. 기록 조회(getHistory)는 읽음 처리를 하지 않는다
# - 비밀(api_id·api_hash·로그인 세션)은 1Password 에서 메모리로만 읽는다
# ★ 메시지 내용·이름·번호는 표준 출력·오류에 찍지 않는다 (LaunchAgent 로그 파일에 남는다)
import asyncio
import fcntl
import os
import sqlite3
import subprocess
import sys
import time
from datetime import datetime, timedelta, timezone

from telethon import TelegramClient, events
from telethon.errors import FloodWaitError
from telethon.sessions import StringSession
from telethon.tl.types import Channel, MessageService, User

HOME = os.path.expanduser("~")
DB_PATH = os.environ.get("TELEGRAM_COLLECTOR_DB", os.path.join(HOME, ".kakaocli", "telegram.db"))
INBOX_DB = os.environ.get("KAKAO_GUI_DB", os.path.join(HOME, ".kakaocli", "kakao-gui.db"))
LOCK_PATH = os.path.join(HOME, ".kakaocli", "telegram-collector.lock")
API_REF = "op://AI-Agents/d7dzgwbde72k3qn6kqafhq3qiq"
SESSION_REF = "op://AI-Agents/ywc5lmhuu2jzainjgaztqzqs4e/password"
BACKFILL_DAYS = 30
BACKFILL_MAX = 500
LOOP_SEC = 60
DIALOGS_EVERY_SEC = 600  # 고르기 화면용 대화 목록을 다시 올리는 간격
DIALOGS_MAX = 300


def log(msg: str) -> None:
    print(f"{datetime.now().strftime('%m-%d %H:%M:%S')} {msg}", flush=True)


def op_env() -> dict:
    env = dict(os.environ)
    if not env.get("OP_SERVICE_ACCOUNT_TOKEN"):
        env["OP_SERVICE_ACCOUNT_TOKEN"] = subprocess.run(
            ["security", "find-generic-password", "-s", "op-sa-agents", "-w"],
            capture_output=True, text=True, check=True,
        ).stdout.strip()
    return env


def op_read(ref: str, env: dict) -> str:
    return subprocess.run(["op", "read", ref], capture_output=True, text=True, check=True, env=env).stdout.strip()


def open_db() -> sqlite3.Connection:
    os.umask(0o077)
    db = sqlite3.connect(DB_PATH, timeout=5)
    db.execute("PRAGMA journal_mode=WAL")
    db.executescript(
        """
        CREATE TABLE IF NOT EXISTS tg_messages (
          seq         INTEGER NOT NULL,              -- 넣거나 고칠 때마다 커지는 번호 (서버 가져오기 커서)
          chat_id     TEXT NOT NULL,                 -- 텔레그램 대화 id (그룹은 음수)
          msg_id      INTEGER NOT NULL,
          chat_title  TEXT,
          chat_kind   TEXT,                          -- user | group
          sender_id   TEXT,
          sender_name TEXT,
          is_from_me  INTEGER NOT NULL DEFAULT 0,
          text        TEXT,
          has_media   INTEGER NOT NULL DEFAULT 0,
          at          INTEGER NOT NULL,              -- 보낸 시각 (초)
          edited      INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY (chat_id, msg_id)
        );
        CREATE INDEX IF NOT EXISTS tg_messages_seq ON tg_messages(seq);
        -- 설정 화면에서 고를 대화 목록 (이름·종류·마지막 시각만. 메시지 내용은 없음)
        CREATE TABLE IF NOT EXISTS tg_dialogs (
          chat_id TEXT PRIMARY KEY,
          title   TEXT NOT NULL,
          kind    TEXT NOT NULL,                     -- user | group
          last_at INTEGER                            -- 마지막 메시지 시각 (초)
        );
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
        """
    )
    return db


def set_meta(db: sqlite3.Connection, key: str, value: str) -> None:
    db.execute("INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", (key, value))
    db.commit()


def allowed_chats() -> set:
    """인박스 설정의 허용 대화 id. 인박스 DB 는 읽기 전용으로 연다"""
    try:
        con = sqlite3.connect(f"file:{INBOX_DB}?mode=ro", uri=True, timeout=5)
        try:
            row = con.execute("SELECT value FROM app_settings WHERE key = 'telegram_allow_chats'").fetchone()
        finally:
            con.close()
    except sqlite3.Error as e:
        log(f"허용 목록 읽기 실패: {type(e).__name__}")
        return set()
    return {s.strip() for s in (row[0] if row else "").split(",") if s.strip()}


def display_name(entity) -> str:
    if entity is None:
        return ""
    if isinstance(entity, User):
        return " ".join(p for p in [entity.first_name, entity.last_name] if p) or (entity.username or "")
    return getattr(entity, "title", "") or ""


class Collector:
    def __init__(self, client: TelegramClient, db: sqlite3.Connection):
        self.client = client
        self.db = db
        self.db_lock = asyncio.Lock()
        self.allowed: set = set()
        self.titles: dict = {}
        self.dialogs_at = 0.0

    def next_seq(self) -> int:
        return (self.db.execute("SELECT COALESCE(MAX(seq), 0) FROM tg_messages").fetchone()[0] or 0) + 1

    async def store(self, chat_id: str, m, edited: bool = False) -> bool:
        if isinstance(m, MessageService) or m.date is None:
            return False
        sender = None
        if not m.out:
            try:
                sender = await m.get_sender()
            except Exception:
                sender = None
            # 그룹 안에서도 봇이 쓴 글은 버린다
            if isinstance(sender, User) and sender.bot:
                return False
        text = m.message or ""
        has_media = 1 if m.media is not None else 0
        if not text and not has_media:
            return False
        kind = "user" if not chat_id.startswith("-") else "group"
        # 네트워크 await(get_sender)를 끝낸 뒤 락 안에서 단일 트랜잭션으로 저장해 on_message·loop 경합을 막는다
        async with self.db_lock:
            with self.db:
                self.db.execute(
                    """INSERT INTO tg_messages (seq, chat_id, msg_id, chat_title, chat_kind, sender_id, sender_name, is_from_me, text, has_media, at, edited)
                       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                       ON CONFLICT(chat_id, msg_id) DO UPDATE SET
                         seq = excluded.seq, chat_title = excluded.chat_title, text = excluded.text,
                         has_media = excluded.has_media, edited = excluded.edited""",
                    (
                        self.next_seq(), chat_id, m.id, self.titles.get(chat_id, ""), kind,
                        str(m.sender_id or ""), "" if m.out else display_name(sender),
                        1 if m.out else 0, text, has_media, int(m.date.timestamp()), 1 if edited else 0,
                    ),
                )
        return True

    async def load_dialogs(self) -> None:
        """대화 목록을 불러 상대 정보 캐시를 채우고(새 로그인 세션은 캐시가 비어 id 만으로 상대를 못 찾는다)
        설정 화면에서 고를 수 있게 tg_dialogs 에 올린다. 봇·구독 채널·나와의 대화는 뺀다. 메시지 내용은 읽지 않는다"""
        rows = []
        async for d in self.client.iter_dialogs(limit=DIALOGS_MAX):
            e = d.entity
            if isinstance(e, User):
                if e.bot or e.is_self or e.deleted:
                    continue
                kind = "user"
            elif isinstance(e, Channel) and e.broadcast:
                continue
            else:
                kind = "group"
            rows.append((str(d.id), display_name(e) or "(이름 없음)", kind, int(d.date.timestamp()) if d.date else None))
        async with self.db_lock:
            with self.db:
                self.db.execute("DELETE FROM tg_dialogs")
                self.db.executemany("INSERT OR REPLACE INTO tg_dialogs (chat_id, title, kind, last_at) VALUES (?, ?, ?, ?)", rows)
                self.db.execute(
                    "INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                    ("dialogs_at", str(int(time.time()))),
                )
        self.dialogs_at = time.monotonic()

    async def refresh_allowed(self) -> None:
        wanted = allowed_chats()
        ok = set()
        reloaded = False
        for cid in wanted:
            try:
                entity = await self.client.get_entity(int(cid))
            except ValueError:
                # 캐시에 없으면 대화 목록을 한 번 다시 불러 본다 (새로 추가한 대화)
                if reloaded:
                    log("허용 대화 하나를 찾지 못함: 대화 목록에 없음")
                    continue
                reloaded = True
                await self.load_dialogs()
                try:
                    entity = await self.client.get_entity(int(cid))
                except Exception as e:
                    log(f"허용 대화 하나를 찾지 못함: {type(e).__name__}")
                    continue
            except Exception as e:
                log(f"허용 대화 하나를 찾지 못함: {type(e).__name__}")
                continue
            if isinstance(entity, User) and entity.bot:
                continue
            self.titles[cid] = display_name(entity)
            ok.add(cid)
        if ok != self.allowed:
            log(f"허용 대화 {len(ok)}개")
        self.allowed = ok

    async def catch_up(self, chat_id: str) -> int:
        """마지막으로 저장한 메시지 뒤를 메운다. 처음이면 최근 30일(최대 500개)"""
        async with self.db_lock:
            last = self.db.execute("SELECT MAX(msg_id) FROM tg_messages WHERE chat_id = ?", (chat_id,)).fetchone()[0]
        n = 0
        if last:
            async for m in self.client.iter_messages(int(chat_id), min_id=last, reverse=True):
                n += await self.store(chat_id, m)
        else:
            since = datetime.now(timezone.utc) - timedelta(days=BACKFILL_DAYS)
            batch = []
            async for m in self.client.iter_messages(int(chat_id), limit=BACKFILL_MAX):
                if m.date and m.date < since:
                    break
                batch.append(m)
            for m in reversed(batch):
                n += await self.store(chat_id, m)
        return n

    async def on_message(self, event, edited: bool = False) -> None:
        cid = str(event.chat_id)
        if cid not in self.allowed:
            return
        await self.store(cid, event.message, edited=edited)

    async def loop(self) -> None:
        while True:
            try:
                if time.monotonic() - self.dialogs_at > DIALOGS_EVERY_SEC:
                    await self.load_dialogs()
                await self.refresh_allowed()
                total = 0
                for cid in sorted(self.allowed):
                    total += await self.catch_up(cid)
                if total:
                    log(f"메운 메시지 {total}개")
                async with self.db_lock:
                    set_meta(self.db, "heartbeat", str(int(time.time())))
                    set_meta(self.db, "source_error", "")
            except FloodWaitError as e:
                log(f"요청이 많아 {e.seconds}초 기다림")
                await asyncio.sleep(e.seconds + 1)
                continue
            except Exception as e:
                log(f"메우기 에러: {type(e).__name__}")
                async with self.db_lock:
                    set_meta(self.db, "source_error", type(e).__name__)
            await asyncio.sleep(LOOP_SEC)


async def main() -> int:
    os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
    # 같은 로그인 세션을 두 프로세스가 동시에 쓰지 않게
    lock = open(LOCK_PATH, "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        log("이미 다른 수집기가 돌고 있어 끝냄")
        return 0
    db = open_db()
    env = op_env()
    client = TelegramClient(
        StringSession(op_read(SESSION_REF, env)), int(op_read(f"{API_REF}/api_id", env)), op_read(f"{API_REF}/api_hash", env),
        device_model="Kakao Inbox Collector", system_version="macOS", app_version="1.0",
        flood_sleep_threshold=300,
    )
    await client.connect()
    if not await client.is_user_authorized():
        # 세션이 끊겼다 (텔레그램 기기 목록에서 종료 등). 재시작 폭주로 로그인을 두드리지 않게 오래 쉰다
        set_meta(db, "source_error", "unauthorized")
        log("로그인 세션이 끊김 — QR 로그인을 다시 해야 함")
        await client.disconnect()
        await asyncio.sleep(3600)
        return 1
    c = Collector(client, db)
    await c.load_dialogs()
    client.add_event_handler(lambda e: c.on_message(e), events.NewMessage())
    client.add_event_handler(lambda e: c.on_message(e, edited=True), events.MessageEdited())
    log("수집 시작")
    loop_task = asyncio.create_task(c.loop())
    await client.run_until_disconnected()
    loop_task.cancel()
    log("연결이 끊겨 끝냄 (launchd 가 다시 켠다)")
    return 1


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
