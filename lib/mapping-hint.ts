import { getProjectPaths } from "./store";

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
  const id = chatId.replace(/'/g, "''");
  return [
    "[인박스 매핑 요청] 이 방은 아직 어느 프로젝트에도 연결되지 않았어.",
    "지금 세션의 프로젝트가 이 고객 것이 맞으면(대화 내용·도메인·고객명으로 판단) 아래 두 가지를 해 줘. 확실하지 않으면 하지 말고 나에게 물어봐.",
    `1) sqlite3 ~/.kakaocli/kakao-gui.db "INSERT OR IGNORE INTO project_paths (chat_id, project_path) VALUES ('${id}', '<이 프로젝트 git 루트 절대경로>')"`,
    "2) /km save 로 인덱스 갱신 (kakao_rooms 에 이 방이 자동으로 들어간다)",
  ].join("\n");
}
