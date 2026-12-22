#!/bin/zsh
# 텔레그램 수집기(scripts/telegram-collector.py)를 LaunchAgent(com.kakao-gui.telegram)로 등록·재시작하고 기동을 확인한다.
# 사용:
#   ./scripts/install-telegram-collector.sh            등록(이미 있으면 다시 읽어 재시작)
#   ./scripts/install-telegram-collector.sh --status   상태·heartbeat·source_error 만 출력
# 상태 출력은 수집기 DB 의 meta 값과 개수만 읽는다 (메시지 내용 열은 읽지 않음)
set -euo pipefail

PROJECT_DIR="${0:A:h:h}"
LABEL="com.kakao-gui.telegram"
DOMAIN="gui/$(id -u)"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DB="${TELEGRAM_COLLECTOR_DB:-$HOME/.kakaocli/telegram.db}"
UV="$(command -v uv)"

status() {
  launchctl print "$DOMAIN/$LABEL" 2>&1 | grep -E "state =|last exit code|pid =" || echo "등록 안 됨"
  if [[ -f "$DB" ]]; then
    sqlite3 -readonly "$DB" "SELECT 'heartbeat ' || (strftime('%s','now') - value) || '초 전' FROM meta WHERE key='heartbeat';
      SELECT 'source_error ' || quote(value) FROM meta WHERE key='source_error';
      SELECT '메시지 ' || COUNT(*) || '개, 대화 ' || COUNT(DISTINCT chat_id) || '개' FROM tg_messages;"
  else
    echo "DB 없음: $DB"
  fi
  tail -5 "$HOME/.kakaocli/telegram-collector.log" 2>/dev/null || true
}

if [[ "${1:-}" == "--status" ]]; then status; exit 0; fi

mkdir -p "$HOME/Library/LaunchAgents" "$HOME/.kakaocli"
sed -e "s#__UV__#$UV#" -e "s#__SCRIPT__#$PROJECT_DIR/scripts/telegram-collector.py#" -e "s#__HOME__#$HOME#g" \
  "$PROJECT_DIR/macos/com.kakao-gui.telegram.plist.template" > "$PLIST"
plutil -lint "$PLIST"
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
launchctl bootstrap "$DOMAIN" "$PLIST"
echo "등록함: $LABEL — 20초 뒤 상태"
sleep 20
status
