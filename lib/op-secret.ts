// 1Password(op) 참조로 비밀 값을 꺼낸다. 값은 메모리에만 두고 로그·DB 에 남기지 않는다
// - 서비스 계정 토큰은 맥 키체인(op-sa-agents)에서 읽는다 (AI-Agents 금고 읽기 권한)
import { execFile } from "node:child_process";
import { promisify } from "node:util";

const run = promisify(execFile);
const OP_BIN = process.env.OP_BIN || "/opt/homebrew/bin/op";
const CACHE_MS = 60 * 60 * 1000;
const cache = new Map<string, { value: string; at: number }>();

async function serviceToken(): Promise<string> {
  const { stdout } = await run("/usr/bin/security", ["find-generic-password", "-s", "op-sa-agents", "-w"], {
    timeout: 10_000,
  });
  return stdout.trim();
}

/** op://금고/항목/필드 → 값. 한 시간 캐시 */
export async function readOpSecret(ref: string): Promise<string> {
  const hit = cache.get(ref);
  if (hit && Date.now() - hit.at < CACHE_MS) return hit.value;
  const token = await serviceToken();
  const { stdout } = await run(OP_BIN, ["read", ref], {
    timeout: 20_000,
    env: { ...process.env, OP_SERVICE_ACCOUNT_TOKEN: token },
  });
  const value = stdout.replace(/\r?\n$/, "");
  if (!value) throw new Error("1Password 값이 비어 있음");
  cache.set(ref, { value, at: Date.now() });
  return value;
}

/** 저장 직후 다시 읽게 캐시를 비운다 */
export function clearOpSecretCache(): void {
  cache.clear();
}
