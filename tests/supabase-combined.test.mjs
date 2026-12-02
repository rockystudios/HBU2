import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFile, readdir } from "node:fs/promises";

const root = new URL("../", import.meta.url);
const sql = await readFile(new URL("supabase/all.sql", root), "utf8");

test("combined SQL is current and includes every Supabase SQL migration", async () => {
  execFileSync(process.execPath, ["supabase/build-combined.mjs", "--check"], { cwd: root });
  const files = (await readdir(new URL("supabase/", root))).filter(name => name.endsWith(".sql") && name !== "all.sql");
  for (const file of files) assert.ok(sql.includes(`-- ========== ${file} ==========`), file);
  assert.equal((sql.match(/-- ========== .*\.sql ==========/g) || []).length, files.length);
});

test("combined SQL preserves the existing gateway and ends with security hardening", () => {
  const pos = name => sql.indexOf(`-- ========== ${name} ==========`);
  assert.match(sql, /begin;[\s\S]*do \$bundle_guard\$/);
  assert.match(sql, /gateway token hash checked by the preflight/);
  assert.doesNotMatch(sql, /insert into private\.hbu_gateway_config/);
  assert.ok(pos("mods-list.sql") < pos("roles.sql"));
  assert.ok(pos("gambling.sql") < pos("gambling-streak-boost.sql"));
  assert.ok(pos("role-editor.sql") < pos("security-hardening.sql"));
  assert.ok(pos("optional-student-id.sql") < pos("security-hardening.sql"));
  assert.match(sql, /commit;\s*$/);
});
