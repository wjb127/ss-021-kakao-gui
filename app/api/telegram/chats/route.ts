import { withTeamApi } from "@/lib/team-auth";
export const GET = withTeamApi(handleGET, "admin");
export const POST = withTeamApi(handlePOST, "admin");
// 텔레그램 수집 대화 고르기
// GET: 수집기가 올린 대화 목록(이름·종류·마지막 시각) + 지금 고른 대화
// POST { allow: string[] }: 고른 대화 id 를 telegram_allow_chats 에 저장 → 수집기가 1분 안에 반영

import { NextRequest, NextResponse } from "next/server";
import Database from "better-sqlite3";
import { existsSync } from "node:fs";
import { getSetting, setSetting } from "@/lib/store";
import { telegramDbPath } from "@/lib/telegram-import";

export const dynamic = "force-dynamic";

const ALLOW_KEY = "telegram_allow_chats";

interface DialogRow {
  chat_id: string;
  title: string;
  kind: string;
  last_at: number | null;
}

function allowSet(): Set<string> {
  return new Set((getSetting(ALLOW_KEY) ?? "").split(",").map((s) => s.trim()).filter(Boolean));
}

async function handleGET() {
  const allowed = allowSet();
  const dbPath = telegramDbPath();
  let dialogs: DialogRow[] = [];
  let heartbeat: number | null = null;
  let sourceError = "";
  let titles = new Map<string, string>();
  if (existsSync(dbPath)) {
    const db = new Database(dbPath, { readonly: true, fileMustExist: true, timeout: 1000 });
    try {
      const has = (name: string) =>
        !!db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?").get(name);
      if (has("tg_dialogs")) {
        dialogs = db.prepare("SELECT chat_id, title, kind, last_at FROM tg_dialogs ORDER BY last_at DESC").all() as DialogRow[];
      }
      if (has("meta")) {
        const meta = db.prepare("SELECT key, value FROM meta").all() as { key: string; value: string }[];
        const m = new Map(meta.map((r) => [r.key, r.value]));
        heartbeat = m.get("heartbeat") ? Number(m.get("heartbeat")) : null;
        sourceError = m.get("source_error") ?? "";
      }
      // 목록(최근 300개) 밖으로 밀려난 고른 대화도 이름을 보여 준다
      if (has("tg_messages")) {
        const rows = db
          .prepare("SELECT chat_id, MAX(chat_title) AS t FROM tg_messages GROUP BY chat_id")
          .all() as { chat_id: string; t: string | null }[];
        titles = new Map(rows.map((r) => [r.chat_id, r.t ?? ""]));
      }
    } finally {
      db.close();
    }
  }
  const listed = new Set(dialogs.map((d) => d.chat_id));
  const chats = dialogs.map((d) => ({
    id: d.chat_id,
    title: d.title,
    kind: d.kind,
    lastAt: d.last_at ? new Date(d.last_at * 1000).toISOString() : null,
    allowed: allowed.has(d.chat_id),
  }));
  for (const id of allowed) {
    if (!listed.has(id)) chats.unshift({ id, title: titles.get(id) || `(목록 밖 대화 ${id})`, kind: id.startsWith("-") ? "group" : "user", lastAt: null, allowed: true });
  }
  return NextResponse.json({
    chats,
    collector: { running: heartbeat !== null && Date.now() / 1000 - heartbeat < 180, heartbeat, error: sourceError },
  });
}

async function handlePOST(req: NextRequest) {
  let body: { allow?: unknown };
  try {
    body = await req.json();
  } catch {
    return NextResponse.json({ error: "요청 형식을 확인해 주세요." }, { status: 400 });
  }
  if (!Array.isArray(body.allow) || !body.allow.every((v) => typeof v === "string" && /^-?\d{1,20}$/.test(v))) {
    return NextResponse.json({ error: "대화 id 목록이 올바르지 않아요." }, { status: 400 });
  }
  const ids = [...new Set(body.allow as string[])];
  setSetting(ALLOW_KEY, ids.join(","));
  return NextResponse.json({ ok: true, count: ids.length });
}
