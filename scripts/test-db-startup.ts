import assert from "node:assert/strict";
import { mkdtempSync, readFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import vm from "node:vm";
import Database from "better-sqlite3";
import ts from "typescript";
import { normalizeKakaoEvents } from "../lib/kakao-events";

const directory = mkdtempSync(path.join(os.tmpdir(), "ss021-db-startup-"));
const queries: string[] = [];
const js = ts.transpileModule(readFileSync("lib/db.ts", "utf8"), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, esModuleInterop: true },
}).outputText;
function boot() {
  const exports: { getDb?: () => Database.Database } = {};
  vm.runInNewContext(js, {
    exports,
    process: { env: { KAKAOGUI_DATA_DIR: directory } },
    require: (name: string) => {
      if (name === "better-sqlite3") return function (file: string) {
        return new Database(file, { verbose: (sql) => queries.push(String(sql)) });
      };
      if (name === "node:path") return path;
      if (name === "node:os") return os;
      if (name === "node:fs") return { mkdirSync: () => {} };
      if (name === "./kakao-events") return { normalizeKakaoEvents };
      throw new Error(name);
    },
  });
  return exports.getDb!();
}
// 최초 변환은 실행하고, 다음 프로세스에서는 스캔 자체를 생략해야 한다.
const first = boot();
assert.equal(queries.filter((sql) => sql.includes("SELECT DISTINCT chat_id FROM messages")).length, 1);
assert.ok(first.prepare("SELECT 1 FROM app_settings WHERE key = ?").get("migration:kakao-events:v1"));
first.close();
queries.length = 0;
const second = boot();
assert.equal(queries.filter((sql) => sql.includes("SELECT DISTINCT chat_id FROM messages")).length, 0);
assert.deepEqual(second.prepare("SELECT COUNT(*) AS count FROM messages").get(), { count: 0 });
second.close();
console.log("DB_STARTUP_OK: 최초 변환 완료 기록, 재시작 시 전체 메시지 스캔 생략");
