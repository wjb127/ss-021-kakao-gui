#!/bin/zsh
# 레이더 병행 관찰: Reply Radar(radar.db)와 인박스(external_*)의 최근 24시간·7일 채널별 '건수'를 비교한다.
# 수집기(collector.db)의 heartbeat·source_error 도 함께 보여 준다.
# ★ 고객 내용(제목·본문)은 읽지도 출력하지도 않는다. 모든 DB 는 읽기 전용(-readonly)으로만 연다.
# ★ WAL 모드 DB(레이더·인박스)는 -wal 이 있으면 immutable 로 열지 않는다(체크포인트 안 된 최신 건이 빠짐).
#
# 사용: ./scripts/compare-radar.sh
# 경로 바꾸기(점검용): RADAR_DB=… KAKAOGUI_DATA_DIR=… INBOX_COLLECTOR_DB=… ./scripts/compare-radar.sh
set -u

RADAR_DB="${RADAR_DB:-$HOME/Library/Application Support/ReplyRadar/radar.db}"
INBOX_DB="${KAKAOGUI_DATA_DIR:-$HOME/.kakaocli}/kakao-gui.db"
COLLECTOR_DB="${INBOX_COLLECTOR_DB:-$HOME/.kakaocli/collector.db}"
CHANNELS=(kmong soomgo kakao)

q() { # q <db> <sql> → 결과 (실패하면 오류를 stderr 로 내고 상태 1)
  local out
  if out=$(sqlite3 -readonly -batch -noheader "$1" "$2" 2>&1); then
    print -r -- "$out"
    return 0
  fi
  # WAL 모드 DB 는 쓰는 프로세스가 꺼져 -wal·-shm 이 없으면 -readonly 로 못 연다.
  # -wal 이 없으면 대기 중인 쓰기가 없다는 뜻이라 이때만 immutable 로 다시 연다
  if [[ "$1" != ":memory:" && -f "$1" && ! -e "$1-wal" ]]; then
    sqlite3 -batch -noheader "file:${1// /%20}?immutable=1" "$2"
    return $?
  fi
  print -u2 -r -- "$out"
  return 1
}

has_table() { # has_table <db> <표 이름>
  [[ -f "$1" ]] || return 1
  [[ "$(q "$1" "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='$2';")" == "1" ]]
}

label() {
  case "$1" in
    kmong) printf '%s' "크몽" ;;
    soomgo) printf '%s' "숨고" ;;
    kakao) printf '%s' "카톡" ;;
  esac
}

now_sec=$(q ":memory:" "SELECT CAST(strftime('%s','now') AS INTEGER);")
print "레이더 병행 관찰 — $(q ":memory:" "SELECT datetime('now','localtime');") (건수만)"
print

# ─── 수집기 상태 ───────────────────────────────────────────
print "[수집기] $COLLECTOR_DB"
if [[ ! -f "$COLLECTOR_DB" ]]; then
  print "  없음 (수집기가 아직 실행되지 않음)"
elif ! has_table "$COLLECTOR_DB" meta; then
  print "  읽기 실패 또는 meta 표 없음"
else
  meta() { q "$COLLECTOR_DB" "SELECT value FROM meta WHERE key='$1';"; }
  hb=$(meta heartbeat)
  if [[ -n "$hb" ]]; then
    hb_local=$(q ":memory:" "SELECT datetime(CAST($hb AS REAL),'unixepoch','localtime');")
    hb_age=$(q ":memory:" "SELECT CAST($now_sec - CAST($hb AS REAL) AS INTEGER);")
    state="정상"
    (( hb_age > 30 )) && state="멈춤 의심(30초 넘게 갱신 없음)"
    print "  heartbeat     : $hb_local (${hb_age}초 전) — $state"
  else
    print "  heartbeat     : 없음"
  fi
  started=$(meta started_at)
  if [[ -n "$started" ]]; then
    started_local=$(q ":memory:" "SELECT datetime(CAST($started AS REAL),'unixepoch','localtime');")
    run_days=$(q ":memory:" "SELECT printf('%.1f', ($now_sec - CAST($started AS REAL)) / 86400.0);")
    print "  시작 시각     : $started_local (${run_days}일째 — 7일 비교는 7일 넘게 돈 뒤에 의미 있음)"
  fi
  err=$(meta source_error)
  if [[ -z "$err" ]]; then
    print "  source_error  : 없음 (알림 DB 읽기 정상)"
  else
    print "  source_error  : $err"
    print "                  → 권한 문제면 시스템 설정 > 개인정보 보호 및 보안 > 전체 디스크 접근 권한에 ~/.kakaocli/bin/inbox-collector 추가"
  fi
  print "  last_rec_id   : $(meta last_rec_id)"
  print "  version       : $(meta version)"
fi
print

# ─── 건수 표 ──────────────────────────────────────────────
radar_ok=0; inbox_ok=0; coll_ok=0
has_table "$RADAR_DB" messages && has_table "$RADAR_DB" threads && radar_ok=1
has_table "$INBOX_DB" external_messages && has_table "$INBOX_DB" external_threads && inbox_ok=1
has_table "$COLLECTOR_DB" events && coll_ok=1

(( radar_ok )) || print "※ 레이더 DB 없음 또는 표 없음: $RADAR_DB"
(( inbox_ok )) || print "※ 인박스 external_* 표 없음 (서버가 새 스키마로 아직 재시작되지 않았을 수 있음): $INBOX_DB"
(( coll_ok )) || print "※ 수집기 events 표 없음: $COLLECTOR_DB"

radar_msgs() { # <채널> <since 초>
  (( radar_ok )) || { printf '%s' '-'; return; }
  q "$RADAR_DB" "SELECT COUNT(*) FROM messages m JOIN threads t ON t.id = m.thread_id WHERE t.channel='$1' AND m.at >= $2;"
}
radar_threads() {
  (( radar_ok )) || { printf '%s' '-'; return; }
  q "$RADAR_DB" "SELECT COUNT(*) FROM threads WHERE channel='$1' AND first_at >= $2;"
}
inbox_msgs() { # 인박스 시각은 ISO 문자열(…T…Z) → strftime('%s') 로 초 단위 비교
  (( inbox_ok )) || { printf '%s' '-'; return; }
  q "$INBOX_DB" "SELECT COUNT(*) FROM external_messages m JOIN external_threads t ON t.id = m.thread_id WHERE t.channel='$1' AND CAST(strftime('%s', m.at) AS INTEGER) >= $2;"
}
inbox_threads() {
  (( inbox_ok )) || { printf '%s' '-'; return; }
  q "$INBOX_DB" "SELECT COUNT(*) FROM external_threads WHERE channel='$1' AND CAST(strftime('%s', first_at) AS INTEGER) >= $2;"
}
coll_events() {
  (( coll_ok )) || { printf '%s' '-'; return; }
  q "$COLLECTOR_DB" "SELECT COUNT(*) FROM events WHERE channel='$1' AND at >= $2;"
}
diff_of() { # 인박스 − 레이더 (둘 다 숫자일 때만)
  if [[ "$1" == <-> && "$2" == <-> ]]; then
    local d=$(( $2 - $1 ))
    (( d > 0 )) && printf '+%s' "$d" || printf '%s' "$d"
  else
    printf '%s' '-'
  fi
}

for window in 24h 7d; do
  case "$window" in
    24h) since=$(( now_sec - 86400 )); title="최근 24시간" ;;
    7d) since=$(( now_sec - 7 * 86400 )); title="최근 7일" ;;
  esac
  print
  print "[$title] 알림 메시지 수 (묶음 수)"
  printf "  %-4s %16s %16s %8s %10s\n" "채널" "레이더" "인박스" "차이" "수집기"
  for ch in $CHANNELS; do
    rm_=$(radar_msgs "$ch" "$since"); rt=$(radar_threads "$ch" "$since")
    im=$(inbox_msgs "$ch" "$since"); it=$(inbox_threads "$ch" "$since")
    ce=$(coll_events "$ch" "$since")
    printf "  %-4s %16s %16s %8s %10s\n" "$(label $ch)" "$rm_ ($rt)" "$im ($it)" "$(diff_of "$rm_" "$im")" "$ce"
  done
done

print
print "참고"
print "  - 차이 = 인박스 − 레이더 (메시지 수). 수집기 = 수집기 DB 에 남은 이벤트 수(보관 7일, 잡담방 카톡 포함)"
print "  - 레이더는 잡담방·광고를 저장 규칙에서 다르게 다룰 수 있어 카톡 건수는 정확히 같지 않을 수 있음"
print "  - 레이더는 미분류 카톡방을 저장만 하고 알리지 않음. 인박스는 external_notify_enabled=1 이면 알림"
