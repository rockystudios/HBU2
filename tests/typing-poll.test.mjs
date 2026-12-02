import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = page.indexOf("    async function pollTyping()");
const end = page.indexOf("\n    window.setInterval(pollTyping", start);
assert.ok(start >= 0 && end > start);

test("typing polls do not overlap and recover after an error", async () => {
  let resolve;
  let calls = 0;
  const context = {
    account: {}, document: { hidden: false }, currentConvo: "everyone",
    typingLine: { textContent: "" },
    appOpen: () => true, creds: () => ({}), isBlocked: () => false,
    rpc: () => {
      calls++;
      return calls === 1 ? new Promise(done => { resolve = done; }) : Promise.reject(new Error("offline"));
    }
  };
  vm.runInNewContext(`let typingPollBusy = false;\n${page.slice(start, end)}`, context);
  const pending = context.pollTyping();
  await context.pollTyping();
  assert.equal(calls, 1);
  resolve([{ username: "Alice" }]);
  await pending;
  assert.equal(context.typingLine.textContent, "Alice is typing…");
  await context.pollTyping();
  assert.equal(context.typingLine.textContent, "");
  await context.pollTyping();
  assert.equal(calls, 3);
});
