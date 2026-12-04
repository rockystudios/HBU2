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

test("leaving survives stale owner messages and explicit rejoining survives replay", () => {
  const groups = {};
  const msg = { id: "abc123xyz", name: "Crew", members: ["rocky", "me", "sigma"], nonce: "a", body: "" };
  g.applyGroupMessage(groups, "me", "rocky", msg, 100);
  g.applyGroupMessage(groups, "me", "me", { ...msg, body: "[[hbu-group-leave-v1]]" }, 200);
  assert.equal(groups.abc123xyz.left, true);
  g.applyGroupMessage(groups, "me", "rocky", msg, 300);
  assert.equal(groups.abc123xyz.left, true);
  g.applyGroupMessage(groups, "me", "rocky", { ...msg, body: "[[hbu-group-add-v1]]@me" }, 250);
  assert.equal(groups.abc123xyz.left, false);
  g.applyGroupMessage(groups, "me", "me", { ...msg, body: "[[hbu-group-leave-v1]]" }, 200);
  assert.equal(groups.abc123xyz.left, false);
  g.applyGroupMessage(groups, "me", "me", { ...msg, body: "[[hbu-group-leave-v1]]" }, 400);
  assert.equal(groups.abc123xyz.left, true);
});

test("creator closure stays closed, including when first discovered from the close event", () => {
  const groups = {};
  const msg = { id: "abc123xyz", name: "Crew", members: ["rocky", "me"], nonce: "a", body: "[[hbu-group-leave-v1]]" };
  g.applyGroupMessage(groups, "me", "rocky", msg, 100);
  assert.equal(groups.abc123xyz.closed, true);
  g.applyGroupMessage(groups, "me", "rocky", { ...msg, body: "[[hbu-group-add-v1]]@me" }, 200);
  assert.equal(groups.abc123xyz.left, true);
});

test("a group first discovered from a re-invitation ignores an older leave event", () => {
  const groups = {};
  const msg = { id: "abc123xyz", name: "Crew", members: ["rocky", "me"], nonce: "a", body: "[[hbu-group-add-v1]]@me" };
  g.applyGroupMessage(groups, "me", "rocky", msg, 300);
  g.applyGroupMessage(groups, "me", "me", { ...msg, body: "[[hbu-group-leave-v1]]" }, 200);
  assert.equal(groups.abc123xyz.left, false);
});

test("strangers cannot issue leave events and single-member updates remain parseable", () => {
  const groups = {};
  const msg = { id: "abc123xyz", name: "Crew", members: ["rocky", "me"], nonce: "a", body: "" };
  g.applyGroupMessage(groups, "me", "rocky", msg, 100);
  assert.equal(g.applyGroupMessage(groups, "me", "stranger", { ...msg, body: "[[hbu-group-leave-v1]]" }, 200), false);
  assert.equal(groups.abc123xyz.left, false);
  assert.ok(g.parseGroupMessage(g.groupHeader(group(["rocky"]), "n") + "removed @me"));
});

test("group delivery reports partial and total failures without retrying successful recipients", async () => {
  const start = page.indexOf("    async function sendGroupMessage(");
  const end = page.indexOf("\n    async function resolveUsers(", start);
  assert.ok(start >= 0 && end > start);
  const calls = [];
  const context = {
    account: { username: "rocky" },
    groupHeader: g.groupHeader,
    sameUser: (a, b) => a.toLowerCase() === b.toLowerCase(),
    sendMessage: async (payload, name) => {
      calls.push(name);
      if (name !== "me") throw new Error("network error");
      return { created_at: "2026-01-01T00:00:00Z" };
    },
    groupCache: {}, convoKey: name => name.toLowerCase(), showToast: () => {}, wait: async () => {},
    Math, Date,
  };
  const send = vm.runInNewContext(`${page.slice(start, end)}; sendGroupMessage`, context);
  const result = await send(group(["rocky", "me", "sigma"]), "hello");
  assert.deepEqual(calls, ["me", "sigma"]);
  assert.match(result.failedRecipients[0], /sigma.*network error/);
  await assert.rejects(send(group(["rocky", "sigma"]), "hello"), /Could not confirm delivery to: sigma/);
});

test("leave and close controls update local membership and warn about unconfirmed recipients", async () => {
  const start = page.indexOf("    async function leaveGroup(");
  const end = page.indexOf("\n    function renderGroupPanel(", start);
  assert.ok(start >= 0 && end > start);
  const meGroup = { ...group(["rocky", "me", "sigma"]), past: ["rocky", "me", "sigma"], updatedAt: 1 };
  const groups = { [meGroup.id]: meGroup };
  const notes = [];
  const opened = [];
  const context = {
    groups, account: { username: "me" }, sameUser: (a, b) => a.toLowerCase() === b.toLowerCase(),
    GROUP_LEAVE: "[[hbu-group-leave-v1]]", confirm: () => true,
    sendGroupMessage: async () => ({ created_at: "2026-01-01T00:00:00Z", failedRecipients: ["sigma (network error)"] }),
    applyGroupMessage: g.applyGroupMessage, saveGroups: () => {}, openConvo: name => opened.push(name),
    showToast: () => {}, addLocalNote: lines => notes.push(lines), Date,
  };
  const leave = vm.runInNewContext(`${page.slice(start, end)}; leaveGroup`, context);
  await leave(meGroup);
  assert.equal(meGroup.left, true);
  assert.equal(opened[0], "everyone");
  assert.match(notes[0].join(" "), /sigma.*network error/);

  const ownerGroup = { ...group(["rocky", "me"], "owner123"), past: ["rocky", "me"], updatedAt: 1 };
  groups[ownerGroup.id] = ownerGroup;
  context.account.username = "rocky";
  await leave(ownerGroup);
  assert.equal(ownerGroup.closed, true);
  assert.equal(ownerGroup.left, true);
});
