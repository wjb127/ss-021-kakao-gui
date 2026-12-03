import { withTeamApi } from "@/lib/team-auth";
export const POST = withTeamApi(handlePOST, "chat");
// 카톡 CDN URL 직접 다운로드 (인박스에서 자체 저장)
// HEAD 는 404 지만 GET 은 인증 없이 통과되는 점 활용
import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { mkdirSync, existsSync } from "node:fs";
import { cp, stat } from "node:fs/promises";
import { getDb } from "@/lib/db";
import path from "node:path";
import os from "node:os";
import { getDownload, recordDownload } from "@/lib/store";
import {
  downloadAttachmentTasks,
  type AttachmentDownloadTask,
} from "@/lib/attachment-downloader";

const execFileAsync = promisify(execFile);

export const dynamic = "force-dynamic";

const SMS_ATTACHMENT_ROOT = path.join(os.homedir(), ".kakaocli", "sms-attachments");

async function downloadSmsAttachment(chatId: string, messageId: string) {
  const row = getDb()
    .prepare("SELECT local_file_path FROM messages WHERE id = ? AND chat_id = ?")
    .get(messageId, chatId) as { local_file_path: string | null } | undefined;
  const source = row?.local_file_path ? path.resolve(row.local_file_path) : "";
  // 이미 다운로드 폴더로 옮겼으면 그 경로를 그대로 돌려준다
  if (source && source.startsWith(DOWNLOAD_DIR + path.sep) && existsSync(source)) {
    return NextResponse.json({ path: source, cached: true });
  }
  if (!source || !source.startsWith(SMS_ATTACHMENT_ROOT + path.sep) || !existsSync(source)) {
    return NextResponse.json({ error: "문자 첨부 원본이 없어요." }, { status: 404 });
  }
  const chatDir = path.join(DOWNLOAD_DIR, chatId);
  // 여러 장은 문자별 폴더(<guid>) 그대로, 한 장은 "<guid>_<파일명>" 으로 (이름 겹침 방지)
  const isDir = (await stat(source)).isDirectory();
  const target = path.join(
    chatDir,
    isDir ? path.basename(source) : `${path.basename(path.dirname(source))}_${path.basename(source)}`,
  );
  if (!target.startsWith(chatDir + path.sep)) {
    return NextResponse.json({ error: "저장 경로 오류" }, { status: 400 });
  }
  mkdirSync(chatDir, { recursive: true });
  await cp(source, target, { recursive: true, force: true });
  recordDownload({ messageId, chatId, filePath: target, url: "", size: 0 });
  return NextResponse.json({ path: target, source: "sms" });
}
export const runtime = "nodejs";
export const maxDuration = 60;

const DOWNLOAD_DIR = path.join(os.homedir(), "Downloads", "kakao-inbox");

interface AttachmentMeta {
  url?: string;
  thumbnailUrl?: string;
  imageUrls?: string[];
  thumbnailUrls?: string[];
  s?: number;
  sl?: number[];
  mt?: string;
  mtl?: string[];
  name?: string;
}

interface DownloadItem {
  url: string;
  size?: number;
  mime?: string;
  name?: string;
}

// kakaocli query 로 메시지 첨부 메타 + localFilePath 조회
async function fetchMessageMeta(
  chatId: string,
  messageId: string,
): Promise<{ attachment: AttachmentMeta | null; localFilePath: string | null }> {
  const KAKAOCLI_BIN = process.env.KAKAOCLI_BIN || "kakaocli";
  const DB = process.env.KAKAOCLI_DB || "";
  const KEY = process.env.KAKAOCLI_KEY || "";
  if (!DB || !KEY) throw new Error("KAKAOCLI_DB / KEY 미설정");
  if (!/^\d+$/.test(chatId) || !/^\d+$/.test(messageId)) {
    throw new Error("chatId / messageId 형식 오류");
  }
  const sql = `SELECT attachment, localFilePath FROM NTChatMessage WHERE chatId=${chatId} AND logId=${messageId} LIMIT 1`;
  const { stdout } = await execFileAsync(
    KAKAOCLI_BIN,
    ["query", sql, "--db", DB, "--key", KEY],
    { maxBuffer: 10 * 1024 * 1024 },
  );
  const rows = JSON.parse(stdout) as Array<[string | null, string | null]>;
  if (rows.length === 0) {
    throw new Error("메시지를 찾을 수 없음");
  }
  const [att, lfp] = rows[0];
  let attachment: AttachmentMeta | null = null;
  if (att) {
    try {
      attachment = JSON.parse(att) as AttachmentMeta;
    } catch {
      attachment = null;
    }
  }
  return { attachment, localFilePath: lfp || null };
}

// MIME → 확장자 추정
function extFromMime(mt?: string): string {
  if (!mt) return "bin";
  const map: Record<string, string> = {
    "image/jpeg": "jpg",
    "image/jpg": "jpg",
    "image/png": "png",
    "image/gif": "gif",
    "image/webp": "webp",
    "video/mp4": "mp4",
    "video/quicktime": "mov",
    "text/plain": "txt",
    "application/pdf": "pdf",
    "application/zip": "zip",
  };
  return map[mt.toLowerCase()] ?? mt.split("/")[1] ?? "bin";
}

function safeName(original: string): string {
  const base = path.basename(original);
  return base.replace(/[^\w가-힣.\-]/g, "_") || "attachment";
}

function buildFileName(
  messageId: string,
  meta: AttachmentMeta,
  index?: number,
): string {
  if (meta.name && index === undefined) return `${messageId}_${safeName(meta.name)}`;
  const ext = extFromMime(meta.mt);
  return index === undefined
    ? `kakao_${messageId}.${ext}`
    : `kakao_${messageId}_${String(index + 1).padStart(2, "0")}.${ext}`;
}

function getDownloadItems(meta: AttachmentMeta): DownloadItem[] {
  if (Array.isArray(meta.imageUrls) && meta.imageUrls.length > 0) {
    return meta.imageUrls
      .map((url, index) => ({
        url,
        size: meta.sl?.[index],
        mime: meta.mtl?.[index],
        name: meta.name,
      }))
      .filter((item) => !!item.url);
  }
  return meta.url
    ? [{
        url: meta.url,
        size: meta.s,
        mime: meta.mt,
        name: meta.name,
      }]
    : [];
}

async function handlePOST(req: NextRequest) {
  try {
    const body = (await req.json()) as {
      chatId?: string;
      messageId?: string;
      force?: boolean;
    };
    const { chatId, messageId, force } = body;
    if (!chatId || !messageId) {
      return NextResponse.json(
        { error: "chatId, messageId 필요" },
        { status: 400 },
      );
    }

    // 이미 인박스에서 다운받았으면 그 경로 반환 (force=true 면 재다운)
    if (!force) {
      const cached = getDownload(messageId);
      if (cached && cached.chatId === chatId && existsSync(cached.filePath)) {
        recordDownload(cached);
        return NextResponse.json({
          path: cached.filePath,
          cached: true,
        });
      }
    }

    // 문자 방: 수집기가 복사해 둔 사본(~/.kakaocli/sms-attachments)을 카톡 다운로드와 같은 폴더로 복사
    if (chatId.startsWith("manual_sms_")) {
      return downloadSmsAttachment(chatId, messageId);
    }

    const meta = await fetchMessageMeta(chatId, messageId);

    // 카톡 앱에서 이미 다운받은 경우 그 경로 우선
    if (!force && meta.localFilePath && existsSync(meta.localFilePath)) {
      recordDownload({ messageId, chatId, filePath: meta.localFilePath, url: "", size: 0 });
      return NextResponse.json({
        path: meta.localFilePath,
        source: "kakao-app",
      });
    }

    if (!meta.attachment) {
      return NextResponse.json(
        { error: "다운로드 URL 없음" },
        { status: 400 },
      );
    }

    const items = getDownloadItems(meta.attachment);
    if (items.length === 0) {
      return NextResponse.json(
        { error: "다운로드 URL 없음" },
        { status: 400 },
      );
    }

    // ~/Downloads/kakao-inbox/<chatId>/<filename>
    const chatDir = path.join(DOWNLOAD_DIR, chatId);
    mkdirSync(chatDir, { recursive: true });

    const targetRoot = items.length === 1
      ? chatDir
      : path.join(chatDir, `kakao_${messageId}`);
    mkdirSync(targetRoot, { recursive: true });

    const tasks: AttachmentDownloadTask[] = [];
    for (let index = 0; index < items.length; index += 1) {
      const item = items[index];
      const fileName = items.length === 1
        ? buildFileName(messageId, { ...meta.attachment, mt: item.mime, name: item.name })
        : buildFileName(messageId, { mt: item.mime, name: item.name }, index);
      const filePath = path.join(targetRoot, fileName);
      if (!filePath.startsWith(targetRoot + path.sep)) {
        return NextResponse.json(
          { error: "저장 경로 오류" },
          { status: 400 },
        );
      }
      tasks.push({
        url: item.url,
        filePath,
        expectedSize: item.size,
      });
    }

    const { savedPaths, errors, totalSize } = await downloadAttachmentTasks(
      tasks,
      { force },
    );

    if (savedPaths.length === 0) {
      return NextResponse.json(
        {
          error: errors.join(" · ") || "다운로드 실패",
          saved: [],
          errors,
          expectedCount: items.length,
        },
        { status: 502 },
      );
    }

    const recordPath = items.length === 1 ? savedPaths[0] : targetRoot;
    const partial = errors.length > 0;

    // 일부 실패는 완료로 기록하지 않는다. 다음 호출에서 실패 항목만 재시도한다.
    if (!partial) {
      recordDownload({
        messageId,
        chatId,
        filePath: recordPath,
        url: items.map((item) => item.url).join("\n"),
        size: totalSize,
      });
    }

    return NextResponse.json({
      path: recordPath,
      paths: savedPaths,
      count: savedPaths.length,
      expectedCount: items.length,
      size: totalSize,
      source: items.length === 1 ? "cdn" : "cdn-multi",
      partial,
      errors,
    });
  } catch (err) {
    console.error("download-attachment 실패:", err instanceof Error ? err.name : "unknown");
    return NextResponse.json({ error: "첨부파일을 다운로드하지 못했어요." }, { status: 500 });
  }
}
