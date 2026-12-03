#!/bin/zsh
# 인박스 수집기(macos/collector)를 빌드하고 Developer ID 로 서명해 ~/.kakaocli/bin/inbox-collector 에 둔다.
# 서명 신원·식별자가 고정돼야 다시 빌드해도 전체 디스크 접근 권한이 유지된다.
# 사용:
#   ./scripts/build-inbox-collector.sh            빌드·서명만 (소스가 바뀌었을 때만 다시 빌드)
#   ./scripts/build-inbox-collector.sh --force    무조건 다시 빌드
#   ./scripts/build-inbox-collector.sh --install  빌드 후 LaunchAgent(com.kakao-gui.collector) 등록·재시작 + 기동 확인
#   ./scripts/build-inbox-collector.sh --status   빌드 없이 LaunchAgent 상태·heartbeat·source_error 만 출력
# 상태 출력은 수집기 DB 의 meta 값만 읽는다 (제목·본문 열은 읽지 않음)
set -euo pipefail

PROJECT_DIR="${0:A:h:h}"
SOURCE_DIR="$PROJECT_DIR/macos/collector"
BIN_DIR="${KAKAOGUI_BIN_DIR:-$HOME/.kakaocli/bin}"
TARGET="$BIN_DIR/inbox-collector"
IDENTIFIER="com.kakao-gui.collector"
LABEL="com.kakao-gui.collector"
DOMAIN="gui/$(id -u)"
COLLECTOR_DB="${INBOX_COLLECTOR_DB:-$HOME/.kakaocli/collector.db}"
# heartbeat 가 이보다 오래되면 멈춘 것으로 본다 (수집기 주기 3초의 10배, 상태 API alive 기준과 같음)
STALE_SEC=30

force=0
install=0
status_only=0
for arg in "$@"; do
  case "$arg" in
    --force) force=1 ;;
    --install) install=1 ;;
    --status) status_only=1 ;;
    *) echo "알 수 없는 옵션: $arg" >&2; exit 2 ;;
  esac
done

# 수집기 DB meta 한 값 읽기 (읽기 전용, 없으면 빈 문자열)
meta_value() {
  sqlite3 -readonly "$COLLECTOR_DB" "SELECT value FROM meta WHERE key = '$1';"
}

# heartbeat 나이(초). 값이 없으면 빈 문자열
heartbeat_age() {
  local hb
  hb="$(meta_value heartbeat)"
  [[ -z "$hb" ]] && return 0
  # 소수점 아래는 버리고 정수 초로 계산한다
  echo $(( $(date +%s) - ${hb%%.*} ))
}

# 상태 출력. 기동 중 + heartbeat 가 STALE_SEC 안이면 0, 아니면 1
# source_error 는 출력만 하고 실패로 치지 않는다 (전체 디스크 접근 권한은 사람이 줘야 함)
print_status() {
  local ok=0 state="미등록" age="" err=""
  if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
    state="$(launchctl print "$DOMAIN/$LABEL" | awk -F' = ' '/^\tstate = / {print $2; exit}')"
    [[ -z "$state" ]] && state="알 수 없음"
  fi
  [[ "$state" == "running" ]] || ok=1
  echo "LaunchAgent: $LABEL ($state)"

  if [[ ! -f "$COLLECTOR_DB" ]]; then
    echo "수집기 DB: 없음 ($COLLECTOR_DB)"
    return 1
  fi
  age="$(heartbeat_age)"
  if [[ -z "$age" ]]; then
    echo "heartbeat: 없음"
    ok=1
  else
    echo "heartbeat: ${age}초 전"
    (( age <= STALE_SEC )) || ok=1
  fi
  err="$(meta_value source_error)"
  if [[ -z "$err" ]]; then
    echo "source_error: (없음)"
  else
    echo "source_error: $err"
    echo "→ 맥에서 할 일: 시스템 설정 > 개인정보 보호 및 보안 > 전체 디스크 접근 권한 > $TARGET 추가"
  fi
  err="$(meta_value sms_error)"
  if [[ -z "$err" ]]; then
    echo "sms_error: (없음)"
  else
    echo "sms_error: $err"
    echo "→ 문자 수집도 같은 전체 디스크 접근 권한이 필요해 (~/Library/Messages/chat.db)"
  fi
  echo "sms_last_rowid: $(meta_value sms_last_rowid)"
  echo "last_rec_id: $(meta_value last_rec_id)"
  echo "version: $(meta_value version)"
  return $ok
}

if [[ $status_only -eq 1 ]]; then
  print_status
  exit $?
fi

SWIFT_FILES=("${(@f)$(find "$SOURCE_DIR" -name '*.swift' | sort)}")
if [[ ${#SWIFT_FILES[@]} -eq 0 || -z "${SWIFT_FILES[1]}" ]]; then
  echo "수집기 소스가 없어: $SOURCE_DIR" >&2
  exit 1
fi

# 소스 중 하나라도 바이너리보다 새로우면 다시 빌드한다
needs_build=$force
if [[ ! -x "$TARGET" ]]; then
  needs_build=1
else
  for file in "${SWIFT_FILES[@]}" "$0"; do
    if [[ "$file" -nt "$TARGET" ]]; then needs_build=1; break; fi
  done
fi

if [[ $needs_build -eq 1 ]]; then
  # ad-hoc 서명으로 넘어가면 재빌드마다 권한이 풀리므로 인증서가 없으면 멈춘다
  IDENTITY="$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')"
  if [[ -z "$IDENTITY" ]]; then
    echo "Developer ID Application 인증서를 찾지 못했어" >&2
    exit 1
  fi

  mkdir -p "$BIN_DIR"
  TEMP_TARGET="$TARGET.tmp.$$"
  trap 'rm -f "$TEMP_TARGET"' EXIT
  xcrun swiftc -O \
    -target arm64-apple-macos13.0 \
    -framework Foundation \
    -lsqlite3 \
    "${SWIFT_FILES[@]}" \
    -o "$TEMP_TARGET"
  chmod 755 "$TEMP_TARGET"
  codesign --force --timestamp=none \
    --identifier "$IDENTIFIER" \
    --sign "$IDENTITY" \
    "$TEMP_TARGET"
  codesign --verify --strict "$TEMP_TARGET"
  mv "$TEMP_TARGET" "$TARGET"
  trap - EXIT
  echo "빌드·서명 완료: $TARGET"
else
  echo "변경 없음, 빌드 건너뜀: $TARGET"
fi

if [[ $install -eq 1 ]]; then
  PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
  mkdir -p "$HOME/Library/LaunchAgents"
  RENDERED="$(mktemp)"
  trap 'rm -f "$RENDERED"' EXIT
  sed -e "s|__HOME__|$HOME|g" -e "s|__BIN__|$TARGET|g" \
    "$PROJECT_DIR/macos/com.kakao-gui.collector.plist.template" > "$RENDERED"
  plutil -lint "$RENDERED"

  if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1 && cmp -s "$RENDERED" "$PLIST"; then
    # 이미 같은 설정으로 등록돼 있으면 새 바이너리로 재시작만 한다
    launchctl kickstart -k "$DOMAIN/$LABEL"
  else
    if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
      launchctl bootout "$DOMAIN/$LABEL"
      # bootout 은 완전히 내려가기 전에 돌아올 수 있어 최대 10초 기다린다
      for _ in {1..20}; do
        launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1 || break
        sleep 0.5
      done
    fi
    cp "$RENDERED" "$PLIST"
    launchctl bootstrap "$DOMAIN" "$PLIST"
    launchctl kickstart -k "$DOMAIN/$LABEL"
  fi
  echo "LaunchAgent 등록·재시작 요청 완료: $LABEL"

  # kickstart 성공 ≠ 수집기 정상 기동. 재시작 뒤 새로 찍힌 heartbeat 를 최대 15초 기다린다
  started="$(date +%s)"
  fresh=0
  for _ in {1..30}; do
    # 수집기가 막 뜬 순간엔 meta 표가 없을 수 있어 조건문 안에서 읽는다 (실패 = 아직 아님)
    if [[ -f "$COLLECTOR_DB" ]] && hb="$(meta_value heartbeat 2>&1)" \
      && [[ "$hb" == <->(|.<->) ]] && (( hb >= started - 1 )); then
      fresh=1; break
    fi
    sleep 0.5
  done
  if ! print_status || [[ $fresh -ne 1 ]]; then
    echo "수집기 기동 확인 실패: LaunchAgent 상태·heartbeat 를 확인해 (로그: ~/.kakaocli/collector-error.log)" >&2
    exit 1
  fi
  echo "수집기 기동 확인 완료"
fi
