import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const slice = (start, end) => {
  const a = page.indexOf(start);
  const b = page.indexOf(end, a);
  assert.ok(a >= 0 && b > a);
  return page.slice(a, b);
};
const loader = slice("    async function loadMessages(settle)", "\n    tabLogin.addEventListener");
const queue = slice("    async function processQueue()", "\n    async function runCommand");
const submit = slice('    messageForm.addEventListener("submit"', "\n    const chatBox");
const deferred = () => {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
};
const tick = () => new Promise(resolve => setImmediate(resolve));

function setup(convo = "everyone") {
  const reads = [];
  const sends = [];
  const context = {
    account: { username: "alice" }, currentConvo: convo, serverMessages: [], pendingMessages: [],
    chatSendRevision: 0, queueRunning: false, messageText: { value: "", focus() {} },
    messageStatus: { textContent: "" }, messageList: { dataset: {} },
    messageForm: { addEventListener(_type, callback) { context.submit = callback; } },
    chatLive: { textContent: "", classList: { add() {}, remove() {} } },
    supabaseMessagesUrl: "/messages", supabaseAnonKey: "key", creds: () => ({}),
    fetch: () => { const result = deferred(); reads.push(result); return result.promise; },
    rpc: () => { const result = deferred(); reads.push(result); return result.promise; },
    sendMessage: () => { const result = deferred(); sends.push(result); return result.promise; },
    isGroupConvo: name => name.startsWith("g:"), groupOf: () => ({}),
    sendGroupMessage: () => { const result = deferred(); sends.push(result); return result.promise; },
    renderMessages: messages => { context.serverMessages = messages; },
    drawMessages() {}, recordConversationActivity() {}, renderConvos() {}, viewingConvo: () => false,
    parseGroupMessage: () => null, markSeen() {}, dropMissingGroup() {}, wait: async () => {},
    setReply() {}, replyPrefix: () => "", showToast() {}, localNotes: [], console, Date, Math,
  };
  vm.createContext(context);
  vm.runInContext(`${loader}\n${queue}\n${submit}`, context);
  return { context, reads, sends };
}

for (const convo of ["everyone", "bob", "g:abc123"]) {
  test(`refresh racing with a ${convo} send never duplicates the message`, async () => {
    const { context: c, reads, sends } = setup(convo);
    if (convo.startsWith("g:")) {
      c.loadGroupMessages = () => { const result = deferred(); reads.push(result); return result.promise; };
    }
    const firstRead = c.loadMessages();
    c.messageText.value = "hello";
    c.submit({ preventDefault() {} });
    await c.loadMessages();
    assert.equal(sends.length, 1);
    assert.equal(reads.length, 1, "refresh is deferred while the send is pending");

    const saved = { id: 1, user: "alice", message: "hello", created_at: "2026-01-01T00:00:00Z" };
    reads[0].resolve(convo === "everyone" ? { ok: true, json: async () => [saved] } : [saved]);
    await firstRead;
    assert.equal(c.serverMessages.length, 0, "a read started before send cannot render the saved message");

    sends[0].resolve({ user: "alice", message: "hello", created_at: saved.created_at, failedRecipients: [] });
    await tick();
    assert.equal(c.serverMessages.length, 1);
    assert.equal(reads.length, 2, "the authoritative history is refreshed after sending");
    reads[1].resolve(convo === "everyone" ? { ok: true, json: async () => [saved] } : [saved]);
    await tick();
    assert.equal(c.serverMessages.length, 1);
    assert.equal(sends.length, 1, "one submission sends only once");
  });
}

test("two intentional identical submissions remain two separate messages", async () => {
  const { context: c, reads, sends } = setup();
  for (let i = 0; i < 2; i++) {
    c.messageText.value = "hello";
    c.submit({ preventDefault() {} });
  }
  assert.equal(sends.length, 1, "the second message waits in the queue");
  sends[0].resolve({ user: "alice", message: "hello", created_at: "2026-01-01T00:00:00Z" });
  await tick();
  assert.equal(sends.length, 2);
  assert.equal(reads.length, 0, "history waits until queued sends finish");
  sends[1].resolve({ user: "alice", message: "hello", created_at: "2026-01-01T00:00:02Z" });
  await tick();
  assert.equal(c.serverMessages.length, 2);
  reads[0].resolve({ ok: true, json: async () => [
    { id: 2, user: "alice", message: "hello", created_at: "2026-01-01T00:00:02Z" },
    { id: 1, user: "alice", message: "hello", created_at: "2026-01-01T00:00:00Z" },
  ] });
  await tick();
  assert.equal(c.serverMessages.length, 2);
});
