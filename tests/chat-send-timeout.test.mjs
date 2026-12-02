import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = page.indexOf("    async function sendMessage(message, receiver)");
const end = page.indexOf('\n    let staffRole = "user";', start);
assert.ok(start >= 0 && end > start);
const definition = page.slice(start, end);

function setup(fetch) {
  const context = {
    fetch, AbortController, setTimeout, clearTimeout,
    supabaseFunctionsUrl: "https://example.test/functions/v1",
    supabaseAnonKey: "test-key", hbuDeviceId: () => "device",
    account: { username: "alice", password: "example" }, chatTextColor: null,
    signOutEverywhere: () => { context.signedOut = true; }
  };
  vm.runInNewContext(definition, context);
  return context;
}

test("a stalled chat send warns before retrying instead of hanging", async () => {
  const context = setup((_url, { signal }) => new Promise((_resolve, reject) => {
    signal.addEventListener("abort", () => reject(new DOMException("Aborted", "AbortError")));
  }));
  context.setTimeout = callback => setTimeout(callback, 0);
  await assert.rejects(context.sendMessage("hello", "everyone"), /may have been sent.*check the chat/);
});

test("chat sends retain authentication error behavior", async () => {
  const context = setup(async () => new Response(JSON.stringify({ error: "Unauthorized" }), { status: 401 }));
  await assert.rejects(context.sendMessage("hello", "everyone"), error => error.status === 401);
  assert.equal(context.signedOut, true);
});
