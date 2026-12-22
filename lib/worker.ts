// 카톡 폴링 워커: kakaocli 주기적 호출 → 새 메시지 감지 → ntfy 푸시
// instrumentation.ts에서 시작됨

import { listChats, listMessages } from "./kakaocli";
import {
  getLastSeen,
  setLastSeen,
  upsertMessages,
  getSetting,
  getCategories,
  pruneDoneExternalThreads,
} from "./store";
import { sendPush } from "./telegram";
import { extractRequestsForChat, isExtractEnabled } from "./request-extractor";
import { importExternalEvents } from "./external-import";
import { importSmsMessages } from "./sms-import";
import { importMail } from "./mail-import";
import { importTelegramMessages } from "./telegram-import";
import { importKmongMessages } from "./kmong-import";
import { noteClientIncoming, processAutoDispatch } from "./auto-dispatch";

const DEFAULT_POLL_SEC = 30;
const MIN_POLL_SEC = 30;
const MAX_POLL_SEC = 600;

// 완료한 외부 알림 묶음 보관 기간과 정리 주기
const EXTERNAL_RETENTION_DAYS = 30;
const EXTERNAL_PRUNE_INTERVAL_MS = 24 * 60 * 60 * 1000;
let lastExternalPruneAt = 0;

/** 완료 후 30일 지난 외부 알림 묶음 삭제. 워커 ON/OFF 와 무관하게 하루 1회 */
function pruneExternalIfDue(now = Date.now()): void {
  if (now - lastExternalPruneAt < EXTERNAL_PRUNE_INTERVAL_MS) return;
  lastExternalPruneAt = now;
  try {
    const removed = pruneDoneExternalThreads(EXTERNAL_RETENTION_DAYS, new Date(now));
    if (removed > 0) console.log(`[worker] 완료 후 ${EXTERNAL_RETENTION_DAYS}일 지난 외부 알림 묶음 ${removed}건 삭제`);
  } catch (e) {
    console.error("[worker] 외부 알림 정리 에러:", e);
  }
}

function getPollIntervalMs(): number {
  const raw = getSetting("poll_interval_sec");
  const n = raw ? parseInt(raw, 10) : DEFAULT_POLL_SEC;
  if (!Number.isFinite(n)) return DEFAULT_POLL_SEC * 1000;
  return Math.max(MIN_POLL_SEC, Math.min(MAX_POLL_SEC, n)) * 1000;
}

// HMR/dev 재시작에서 다중 실행 방지
const GLOBAL_KEY = "__kakaoInboxWorker__";

interface GlobalWithWorker {
  [GLOBAL_KEY]?: { timeout: NodeJS.Timeout | null; running: boolean; stopped: boolean };
}

export function startWorker(): void {
  const g = globalThis as GlobalWithWorker;
  if (g[GLOBAL_KEY]?.timeout) {
    console.log("[worker] 이미 실행 중 — 스킵");
    return;
  }
  console.log("[worker] 폴링 시작 (default=" + DEFAULT_POLL_SEC + "s, 매 tick마다 재계산)");

  const state: GlobalWithWorker[typeof GLOBAL_KEY] = {
    timeout: null,
    running: false,
    stopped: false,
  };
  g[GLOBAL_KEY] = state;

  const schedule = (ms: number) => {
    if (state.stopped) return;
    state.timeout = setTimeout(async () => {
      await tick(state);
      schedule(getPollIntervalMs());
    }, ms);
  };

  // 시작 직후 즉시 1회 → 이후 설정값 기반 재귀 스케줄링
  schedule(0);
}

async function tick(state: { running: boolean }): Promise<void> {
  if (state.running) return; // 겹침 방지
  state.running = true;

  try {
    pruneExternalIfDue();

    // 수집기 DB → external_* 가져오기. 워커 ON/OFF 와 무관 (알림은 external_notify_enabled 로 따로 켬)
    try {
      const r = await importExternalEvents(new Date(), { pollIntervalMs: getPollIntervalMs() });
      if (r.imported > 0 || r.pushed > 0) {
        console.log(
          `[worker] 외부 알림 가져옴 ${r.imported}건 (새 묶음 ${r.created}, 알림 ${r.pushed}, 버림 ${r.dropped})`,
        );
      }
    } catch (e) {
      console.error("[worker] 외부 알림 가져오기 에러:", e);
    }

    // 수집기 DB 문자(SMS·RCS) → 문자 대화방. 워커 ON/OFF 와 무관 (고객 번호 알림만 worker_enabled 를 따름)
    try {
      const r = await importSmsMessages(new Date(), { pollIntervalMs: getPollIntervalMs() });
      if (r.imported > 0 || r.pushed > 0 || r.attachments > 0) {
        console.log(`[worker] 문자 가져옴 ${r.imported}건 (대화방 ${r.chats}, 알림 ${r.pushed}, 첨부 ${r.attachments})`);
      }
    } catch (e) {
      console.error("[worker] 문자 가져오기 에러:", e);
    }

    // 텔레그램 수집기 DB → 텔레그램 대화방. 워커 ON/OFF 와 무관 (고객 방 알림만 worker_enabled 를 따름)
    try {
      const r = await importTelegramMessages(new Date(), { pollIntervalMs: getPollIntervalMs() });
      if (r.imported > 0 || r.pushed > 0) {
        console.log(`[worker] 텔레그램 가져옴 ${r.imported}건 (대화방 ${r.chats}, 알림 ${r.pushed})`);
      }
    } catch (e) {
      console.error("[worker] 텔레그램 가져오기 에러:", e instanceof Error ? e.message : e);
    }

    // 크몽 수집기 DB → 크몽 대화방. 워커 ON/OFF 와 무관 (고객 방 알림만 worker_enabled 를 따름)
    try {
      const r = await importKmongMessages(new Date(), { pollIntervalMs: getPollIntervalMs() });
      if (r.imported > 0 || r.pushed > 0) {
        console.log(`[worker] 크몽 가져옴 ${r.imported}건 (대화방 ${r.chats}, 알림 ${r.pushed})`);
      }
    } catch (e) {
      console.error("[worker] 크몽 가져오기 에러:", e instanceof Error ? e.message : e);
    }

    // 지메일·네이버 메일(IMAP) → 메일 대화방. 1분에 한 번만 서버를 연다. 기다리지 않는다
    void importMail(new Date())
      .then((r) => {
        if (r.imported > 0 || r.pushed > 0) console.log(`[worker] 메일 가져옴 ${r.imported}건 (알림 ${r.pushed})`);
      })
      .catch((e) => console.error("[worker] 메일 가져오기 에러:", e instanceof Error ? e.message : e));

    // 고객 메시지 자동 처리: 2분 모은 대기열을 프로젝트 Claude 세션으로 넘긴다 (auto_dispatch_enabled 일 때만)
    try {
      await processAutoDispatch(new Date());
    } catch (e) {
      console.error("[worker] 자동 처리 에러:", e instanceof Error ? e.message : e);
    }

    const enabled = getSetting("worker_enabled");
    if (enabled !== "1") return; // 워커 OFF

    const chats = await listChats(50);
    if (chats.length === 0) return;

    // 카테고리 매핑 로드
    const categories = await getCategories();

    // 최근 활동 채팅 상위 10개만 검사 (kakaocli 부하 줄이기)
    const recent = [...chats]
      .sort((a, b) => b.last_message_at.localeCompare(a.last_message_at))
      .slice(0, 10);

    // 요청 추출: last_seen과 무관하게 client 채팅마다 시도.
    // (추출은 extract_state 커서 + 디바운스로 자체 게이팅되므로 중복 실행 안전)
    if (isExtractEnabled()) {
      for (const chat of recent) {
        if ((categories[chat.id] ?? null) !== "client") continue;
        try {
          const r = await extractRequestsForChat(chat.id);
          if (r.ok && r.inserted) {
            console.log(`[worker] 요청 ${r.inserted}건 추출 — ${chat.display_name}`);
          }
        } catch (e) {
          console.error("[worker] 요청 추출 에러:", e);
        }
      }
    }

    for (const chat of recent) {
      const category = categories[chat.id] ?? null;
      const lastSeen = getLastSeen(chat.id);

      // 첫 폴링: 알림 없이 baseline만 기록
      if (!lastSeen) {
        setLastSeen(chat.id, chat.last_message_at);
        continue;
      }

      // last_message_at이 변하지 않았으면 스킵
      if (chat.last_message_at <= lastSeen) continue;

      // 새 메시지 가져오기 (1일치)
      const msgs = await listMessages(chat.id, "1d", 50);
      const newOnes = msgs.filter(
        (m) => m.timestamp > lastSeen && !m.is_from_me && !m.is_deleted,
      );

      // 캐시 (10명 이하만)
      if (chat.member_count > 0 && chat.member_count <= 10) {
        upsertMessages(msgs);
      }

      // 가장 최신 timestamp로 갱신 (내 메시지 포함)
      const latest = msgs.reduce(
        (max, m) => (m.timestamp > max ? m.timestamp : max),
        lastSeen,
      );
      setLastSeen(chat.id, latest);

      if (newOnes.length === 0) continue;

      // 고객 카테고리만 푸시 (그 외는 baseline만 갱신, 알림 스킵)
      // 미분류 카톡방 알림은 수집기 경로(external-import)가 맡는다 — 카톡 알림이 꺼진(무음) 방은 오지 않는다
      if (category !== "client") continue;
      noteClientIncoming(chat.id, chat.display_name || "");

      // 푸시: 마지막 메시지 1개만 (대량 알림 방지)
      const last = newOnes[newOnes.length - 1];
      const baseUrl = getSetting("app_url") || "http://localhost:3032";
      const previewText = last.type === "photo" ? "[사진]" : last.text || `[${last.type}]`;
      const summary = newOnes.length > 1
        ? `${previewText} (외 ${newOnes.length - 1}건)`
        : previewText;

      await sendPush({
        title: chat.display_name || "(알 수 없음)",
        message: summary,
        click: `${baseUrl}/?chat=${encodeURIComponent(chat.id)}`,
        priority: "default",
        tags: ["speech_balloon"],
      });
    }
  } catch (err) {
    console.error("[worker] tick 에러:", err);
  } finally {
    state.running = false;
  }
}
