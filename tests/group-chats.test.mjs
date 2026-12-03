import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const a = page.indexOf("/* groups:start */");
const b = page.indexOf("/* groups:end */");
assert.ok(a >= 0 && b > a);
const g = vm.runInNewContext(`${page.slice(a, b)}; ({ parseGroupMessage, groupHeader, parseMemberList, newGroupId, groupsCreatedThisMonth, applyGroupMessage })`, { Date, Set, Math, Number, Object, JSON });

const group = (members, id = "abc123xyz") => ({ id, name: "Crew", members });

test("headers round trip and plain DMs are not groups", () => {
  const text = g.groupHeader(group(["rocky", "sigma", "fdij"]), "n1x") + "hello @sigma";
  const parsed = g.parseGroupMessage(text);
  assert.deepEqual(JSON.parse(JSON.stringify(parsed)), { id: "abc123xyz", name: "Crew", members: ["rocky", "sigma", "fdij"], nonce: "n1x", body: "hello @sigma" });
  assert.equal(g.parseGroupMessage("hey [[g:abc123xyz|Crew|a,b|n]] there"), null);
  assert.equal(g.parseGroupMessage("[[g:abc123xyz|Crew|a,a|n]]x"), null);
});

test("member lists accept @names with commas or spaces", () => {
  assert.deepEqual([...g.parseMemberList("@sigma, @rocky @fdij,@Sigma")], ["sigma", "rocky", "fdij"]);
});

test("three groups per month, counted from the creation time in the id", () => {
  const now = Date.UTC(2026, 11, 3);
  const mk = (time, owner = "rocky") => { const id = g.newGroupId(time, () => 0.5); return [id, group([owner, "x"], id)]; };
  const groups = Object.fromEntries([mk(now), mk(now + 1000), mk(now + 2000), mk(Date.UTC(2026, 10, 3)), mk(now + 3000, "sigma")]);
  assert.equal(g.groupsCreatedThisMonth(groups, "Rocky", now), 3);
});

test("only the creator can change members", () => {
  const groups = {};
  const created = { id: "abc123xyz", name: "Crew", members: ["rocky", "sigma", "me"], nonce: "a", body: "" };
  assert.equal(g.applyGroupMessage(groups, "me", "rocky", created, 100), true);
  const hijack = { ...created, members: ["sigma", "me"], nonce: "b" };
  g.applyGroupMessage(groups, "me", "sigma", hijack, 200);
  assert.deepEqual([...groups.abc123xyz.members], ["rocky", "sigma", "me"]);
  g.applyGroupMessage(groups, "me", "rocky", { ...created, members: ["rocky", "sigma"] }, 300);
  assert.equal(groups.abc123xyz.left, true);
  // stale owner message does not undo the removal
  g.applyGroupMessage(groups, "me", "rocky", created, 150);
  assert.equal(groups.abc123xyz.left, true);
});

test("strangers cannot post into a group or invite without being the creator", () => {
  const groups = {};
  const msg = { id: "abc123xyz", name: "Crew", members: ["rocky", "me"], nonce: "a", body: "" };
  assert.equal(g.applyGroupMessage(groups, "me", "sigma", msg, 1), false);
  assert.deepEqual(groups, {});
  g.applyGroupMessage(groups, "me", "rocky", msg, 2);
  assert.equal(g.applyGroupMessage(groups, "me", "sigma", msg, 3), false);
});
