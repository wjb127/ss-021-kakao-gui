#!/bin/zsh
# 크몽 수집기(scripts/kmong-collector.py)를 LaunchAgent(com.kakao-gui.kmong)로 등록·재시작한다.
# 사용:
#   ./scripts/install-kmong-collector.sh            등록(이미 있으면 다시 읽음)
#   ./scripts/install-kmong-collector.sh --status   상태·메타·개수만 출력 (메시지 내용은 읽지 않음)
# 조회는 ego lite 로그인 세션으로 한다. ego lite 가 크몽에서 로그아웃되면 source_error=unauthorized
set -euo pipefail

PROJECT_DIR="${0:A:h:h}"
LABEL="com.kakao-gui.kmong"
DOMAIN="gui/$(id -u)"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

status() {
  launchctl print "$DOMAIN/$LABEL" 2>&1 | grep -E "state =|last exit code|runs =" || echo "등록 안 됨"
  /usr/bin/python3 -I - <<'PY'
import os, sqlite3, time
p = os.path.expanduser("~/.kakaocli/kmong.db")
if not os.path.exists(p):
    print("DB 없음:", p)
else:
    db = sqlite3.connect(p)
    meta = dict(db.execute("SELECT key, value FROM meta"))
    now = time.time()
    print("heartbeat", int(now - float(meta.get("heartbeat") or 0)), "초 전 / 마지막 조회", int(now - float(meta.get("last_run") or 0)), "초 전")
    print("source_error", repr(meta.get("source_error", "")), "read_safe", repr(meta.get("read_safe", "")))
    print("메시지", db.execute("SELECT COUNT(*) FROM km_messages").fetchone()[0], "개, 대화", db.execute("SELECT COUNT(*) FROM km_groups").fetchone()[0], "개")
PY
  tail -5 "$HOME/.kakaocli/kmong-collector.log" 2>/dev/null || true
}

if [[ "${1:-}" == "--status" ]]; then status; exit 0; fi

mkdir -p "$HOME/Library/LaunchAgents" "$HOME/.kakaocli"
sed -e "s#__SCRIPT__#$PROJECT_DIR/scripts/kmong-collector.py#" -e "s#__HOME__#$HOME#g" \
  "$PROJECT_DIR/macos/com.kakao-gui.kmong.plist.template" > "$PLIST"
plutil -lint "$PLIST"
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
launchctl bootstrap "$DOMAIN" "$PLIST"
echo "등록함: $LABEL — 10초 뒤 상태"
sleep 10
status
