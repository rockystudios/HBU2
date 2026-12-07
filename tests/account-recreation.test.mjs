import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { sqlSection } from "./sql-section.mjs";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const sql = sqlSection("account-recreation.sql");
const bundle = fs.readFileSync(path.join(root, "supabase/all.sql"), "utf8");
const html = fs.readFileSync(path.join(root, "index.html"), "utf8");
const edge = fs.readFileSync(path.join(root, "supabase/functions/send-message/index.ts"), "utf8");

test("the recreation migration shares the bundle transaction", () => {
  assert.equal((bundle.match(/^begin;$/gm) || []).length, 1);
  assert.equal((bundle.match(/^commit;$/gm) || []).length, 1);
  assert.match(sql, /notify pgrst, 'reload schema';\s*$/);
});

test("student ID type migration recreates dependent triggers and preserves their enabled state", () => {
  assert.match(bundle, /select t\.tgname, pg_get_triggerdef\(t\.oid\) as definition, t\.tgenabled/i);
  assert.match(bundle, /d\.refobjsubid = student_id_attnum/i);
  assert.match(bundle, /execute trigger_definitions\[trigger_index\]/i);
  assert.match(bundle, /enable replica trigger/i);
  assert.match(bundle, /enable always trigger/i);
  assert.match(bundle, /if column_type <> 'text'::regtype then/i);
});

test("existing accounts must re-create with the original credentials; new accounts and Rocky are exempt", () => {
  assert.match(sql, /add column if not exists recreation_required boolean not null default true/i);
  assert.match(sql, /alter column recreation_required set default false/i);
  assert.match(sql, /lower\(username\) = 'rocky' and recreation_required/i);
  assert.match(sql, /password <> crypt\(p_password, existing_account\.password\)/i);
  assert.match(sql, /recreation_required = false where username = new_username/i);
});

test("recreation redeems a valid unused invite without deleting the existing account row", () => {
  assert.match(sql, /where i\.code = normalized_code and i\.redeemed_at is null for update/i);
  assert.match(sql, /update public\.hbu_invites set redeemed_by = new_username, redeemed_at = now\(\)/i);
  assert.doesNotMatch(sql, /\bdelete\s+from\s+public\.accounts\b/i);
  assert.match(sql, /Existing accounts keep their existing invites; only new accounts get three/);
});

test("legacy login explains account recreation without counting the correct password as a failed login", () => {
  assert.match(sql, /Re-create your account using the same username and password and an unused invitation code/);
  assert.match(edge, /Re-create your account using the same username and password[\s\S]{0,150}throw new UserError\(result\.message, 403\)/);
  assert.match(html, /setAuthMode\(true\);[\s\S]{0,160}authUsername\.value = username;[\s\S]{0,100}authPassword\.value = password;/);
  assert.match(html, /const password = account\.password;[\s\S]{0,150}authPassword\.value = password;/);
});

test("existing DM authentication paths use the recreation-aware login function", () => {
  for (const fn of ["hbu_get_dms", "hbu_dm_partners", "hbu_inbox", "hbu_send"]) {
    const body = sql.match(new RegExp(`create or replace function public\\.${fn}\\([\\s\\S]*?\\n\\$\\$;`))?.[0];
    assert.ok(body, `missing ${fn}`);
    assert.match(body, /public\.hbu_login\(p_username, p_password\)/, `${fn} must enforce the account recreation gate`);
  }
});
