import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile, readdir } from "node:fs/promises";

const root = new URL("../", import.meta.url);
const sql = await readFile(new URL("supabase/all.sql", root), "utf8");

test("supabase holds a single SQL file", async () => {
  const files = (await readdir(new URL("supabase/", root))).filter(name => name.endsWith(".sql"));
  assert.deepEqual(files, ["all.sql"]);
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
