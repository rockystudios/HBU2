import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = page.indexOf("    const RESTART_UTC_MINUTES");
const end = page.indexOf("    const restartNoticeText", start);
assert.ok(start >= 0 && end > start);
const context = vm.createContext({});
vm.runInContext(page.slice(start, end) + "\nthis.stage = restartNoticeStage;", context);
const at = time => context.stage(new Date(`2026-12-02T${time}:00Z`));

test("restart notices cover both scheduled restart windows", () => {
  for (const [before, hour] of [["09", "10"], ["11", "12"], ["23", "24"]]) {
    assert.equal(at(`${before}:49`), "");
    assert.equal(at(`${before}:50`), "10");
    assert.equal(at(`${before}:54`), "10");
    assert.equal(at(`${before}:55`), "5");
    assert.equal(at(`${before}:59`), "5");
    assert.equal(at(`${hour === "24" ? "00" : hour}:00`), "now");
    assert.equal(at(`${hour === "24" ? "00" : hour}:09`), "now");
    assert.equal(at(`${hour === "24" ? "00" : hour}:10`), "");
  }
});

test("restart notice schedule matches the workflow cron", async () => {
  const workflow = await readFile(new URL("../.github/workflows/daily-supabase-restart.yml", import.meta.url), "utf8");
  assert.match(workflow, /cron: "0 \*\/2 \* \* \*"/);
});
