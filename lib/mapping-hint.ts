import { getProjectPaths } from "./store";

function sqlLiteral(v: string): string {
  return v.replace(/'/g, "''");
}

/** 받는 세션이 할 일: 맞는 프로젝트면 project_paths 연결 + /km save */
function mappingSteps(chatId: string): string[] {
  return [
    "지금 세션의 프로젝트가 이 고객 것이 맞으면(대화 내용·도메인·고객명으로 판단) 아래 두 가지를 해 줘. 확실하지 않으면 하지 말고 나에게 물어봐.",
    `1) sqlite3 ~/.kakaocli/kakao-gui.db "INSERT OR IGNORE INTO project_paths (chat_id, project_path) VALUES ('${sqlLiteral(chatId)}', '<이 프로젝트 git 루트 절대경로>')"`,
    "2) /km save 로 인덱스 갱신 (kakao_rooms 에 이 방이 자동으로 들어간다)",
  ];
}

/**
 * 복사한 대화를 다른 Claude 세션에 붙여 넣을 때 같이 가는 매핑 안내.
 * 연결된 방이면 프로젝트를 알려 주고, 안 된 방이면 '맞는 프로젝트면 연결 + /km save' 를 요청한다
 * (/km save 는 project_paths 를 읽어 인덱스의 kakao_rooms 를 채운다)
 */
export function mappingHint(chatId: string): string {
  const paths = getProjectPaths(chatId);
  if (paths.length > 0) {
    return `인박스 연결 프로젝트: ${paths.map((p, i) => (i === 0 && paths.length > 1 ? `${p} (대표)` : p)).join(", ")}`;
  }
  return ["[인박스 매핑 요청] 이 방은 아직 어느 프로젝트에도 연결되지 않았어.", ...mappingSteps(chatId)].join("\n");
}

/**
 * 오른쪽 패널 '매핑 요청 복사' 버튼용 단독 프롬프트. 대화 없이 붙여 넣어도 어느 방인지 알 수 있게 방 이름을 넣는다.
 * 이미 연결된 방이면 현재 연결을 알려 주고, 추가 연결(관련 프로젝트)로 처리하게 한다.
 */
export function mappingRequestPrompt(chatId: string, roomName?: string): string {
  const paths = getProjectPaths(chatId);
  const label = roomName?.trim() ? `'${roomName.trim()}' 방(chat_id ${chatId})` : `chat_id ${chatId} 방`;
  const head = paths.length > 0
    ? [
        `[인박스 매핑 요청] 카톡 ${label}을 이 프로젝트에도 연결해 줘.`,
        `이미 연결된 프로젝트: ${paths.join(", ")} (첫 번째가 대표). 지금 프로젝트가 이미 목록에 있으면 할 일 없어.`,
      ]
    : [`[인박스 매핑 요청] 카톡 ${label}이 아직 어느 프로젝트에도 연결되지 않았어.`];
  return [...head, ...mappingSteps(chatId)].join("\n");
}
