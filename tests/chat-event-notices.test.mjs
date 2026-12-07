import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { stripTypeScriptTypes } from "node:module";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const edge = await readFile(new URL("../supabase/functions/send-message/index.ts", import.meta.url), "utf8");

function extract(source, start, end) {
  const a = source.indexOf(start);
  const b = source.indexOf(end, a);
  assert.ok(a >= 0 && b > a);
  return source.slice(a, b);
}

test("signup announcements are merged into any chat without duplicates or DM activity changes", () => {
  const code = extract(page, "    function mergeJoinAnnouncements(", "\n    // Command help");
  const merge = vm.runInNewContext(`${code}; mergeJoinAnnouncements`);
  const join = { id: 8, user: "mod-bot", message: "Alice just joined!", created_at: "2026-01-01T00:00:02Z" };
  const dm = { user: "Bob", message: "hello", created_at: "2026-01-01T00:00:01Z" };
  const rows = merge([dm, join], [join]);
  assert.equal(rows.length, 2);
  assert.equal(rows[0], dm);
  assert.equal(rows[1].message, join.message);
  assert.equal(rows[1].globalJoin, true);
  assert.equal(rows[1].id, undefined);
  const load = extract(page, "    async function loadMessages(", "\n    async function updateSignupTabVisibility");
  assert.match(load, /renderMessages\(mergeJoinAnnouncements\(messages, result\.announcements\)\)/);
  assert.match(load, /const latestMessage = messages\[messages\.length - 1\]/);
});

for (const convo of ["everyone", "arlington:main", "school:barrett", "Bob", "g:group"]) {
  test(`new-account announcements appear in ${convo}`, async () => {
    const join = { id: 8, user: "mod-bot", message: "Alice just joined!", created_at: "2026-01-01T00:00:02Z" };
    const message = { user: "Bob", message: "hello", created_at: "2026-01-01T00:00:01Z" };
    const context = {
      account: { username: "Rocky" }, currentConvo: convo, chatSendRevision: 0, pendingMessages: [],
      window: { HBUDmCrypto: { prepare: async () => {}, decryptForRows: async rows => rows } },
      adminCall: async (_action, options) => options.receiver === "hbu:signup-announcements" ? { announcements: [join] } : { messages: [message] },
      rpc: async () => [message], creds: () => ({}), parseGroupMessage: () => null,
      isGroupConvo: name => name.startsWith("g:"), groupOf: () => ({}),
      loadGroupMessages: async () => [message], renderMessages: rows => { context.rendered = rows; },
      recordConversationActivity() {}, viewingConvo: () => false, markSeen() {}, renderConvos() {},
      chatLive: { classList: { add() {}, remove() {} } }, messageStatus: { textContent: "" },
      console, Date,
    };
    const merge = extract(page, "    function mergeJoinAnnouncements(", "\n    // Command help");
    const load = extract(page, "    async function loadMessages(", "\n    async function updateSignupTabVisibility");
    vm.runInNewContext(`${merge}\n${load}\nglobalThis.run = loadMessages;`, context);
    await context.run();
    assert.equal(context.rendered.length, 2);
    assert.equal(context.rendered[1].message, "Alice just joined!");
  });
}

test("global announcements load only actual signup notices from mod-bot", async () => {
  const code = stripTypeScriptTypes(extract(edge, "async function loadJoinAnnouncements()", "\nasync function loginAccount"));
  let query = "";
  const context = {
    BOT: "mod-bot", enc: encodeURIComponent,
    db: async path => {
      query = path;
      return [{ message: "Alice just joined!" }, { message: "not a signup" }, { message: "@Alice just joined!" }];
    },
  };
  const load = vm.runInNewContext(`${code}; loadJoinAnnouncements`, context);
  const rows = await load();
  assert.equal(rows.length, 1);
  assert.equal(rows[0].message, "Alice just joined!");
  assert.match(query, /receiver=eq\.everyone&user=eq\.mod-bot/);
  assert.match(query, /deleted_at=is\.null/);
  const handler = extract(edge, "async function handleRequest(", "\nDeno.serve");
  assert.ok(handler.indexOf("const realName: string = await loginRes.json()") < handler.indexOf('body.receiver === "hbu:signup-announcements"'));
  assert.match(handler, /if \(action === "load_chat"\) \{[\s\S]*?hbu:signup-announcements/);
});

test("spam mute notices are posted in the triggering room", async () => {
  const code = stripTypeScriptTypes(extract(edge, "const SPAM_FAST_MS", "\nconst likeEscape"));
  const notices = [];
  const context = {
    Date, Map, isAdmin: () => false, enc: encodeURIComponent,
    db: async () => {}, log: async () => {},
    botPost: async (...args) => notices.push(args),
    UserError: class extends Error {},
  };
  const spamCheck = vm.runInNewContext(`${code}; spamCheck`, context);
  await spamCheck("Alice", "one", "school:example");
  await spamCheck("Alice", "two", "school:example");
  await assert.rejects(spamCheck("Alice", "three", "school:example"), /muted/);
  assert.equal(notices[0][1], "school:example");
  assert.match(notices[0][0], /Alice.*muted/);
});

test("role announcements go to the selected public room and reject private conversations before updating", async () => {
  const section = extract(edge, '  if (action === "admin_set_role") {', '\n  if (action === "admin_bot_block"');
  const code = stripTypeScriptTypes(`async function changeRole(action, body, target) { ${section} }`);
  const posts = [];
  const patches = [];
  const context = {
    staff: "Rocky", adminOnly() {}, isAdmin: () => false,
    ARLINGTON_SCHOOL_SLUGS: new Set(["example"]),
    roleDefs: async () => new Map([["mod", { label: "Moderator" }]]),
    roleOf: async () => "user", db: async (...args) => patches.push(args),
    log: async () => {}, botPost: async (...args) => posts.push(args),
    enc: encodeURIComponent, json: value => value, console: { error() {} },
    UserError: class extends Error {},
  };
  const change = vm.runInNewContext(`${code}; changeRole`, context);
  await assert.rejects(change("admin_set_role", { role: "mod", receiver: "Bob" }, { username: "Alice" }), /main or school chat/);
  assert.equal(patches.length, 0);
  await change("admin_set_role", { role: "mod", receiver: "school:example" }, { username: "Alice" });
  assert.equal(posts[0][1], "school:example");
  assert.match(posts[0][0], /Alice.*Moderator/);
  context.botPost = async () => { throw new Error("offline"); };
  const result = await change("admin_set_role", { role: "mod", receiver: "everyone" }, { username: "Alice" });
  assert.match(result.warning, /role was saved.*notice could not be posted/i);
});
