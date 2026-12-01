import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const source = await readFile(new URL("../index.html", import.meta.url), "utf8");

test("login form has no image challenge", () => {
  assert.doesNotMatch(source, /auth-image-check|auth-challenge-image|auth-challenge-answer|loadImageChallenge/);
  assert.match(source, /action: signupMode \? "signup" : "login"/);
  assert.match(source, /authForm\.addEventListener\("submit"/);
});

test("chat startup does not load an image challenge", () => {
  assert.match(source, /showChat\(\);\s*route\(\);/);
});

test("account requests allow 30 seconds and report a timeout", async () => {
  const definition = source.match(/    async function authFetch\(url, options = \{\}\) \{[\s\S]*?\n    \}\n\n    async function rpc/)[0].replace(/\n\n    async function rpc$/, "");
  let timeout, duration;
  const context = vm.createContext({
    AbortController, location: { origin: "https://example.test" },
    setTimeout: (callback, ms) => { timeout = callback; duration = ms; return 1; },
    clearTimeout() {}, console: { error() {} },
    fetch: (_url, { signal }) => new Promise((_, reject) => signal.addEventListener("abort", () => reject(Object.assign(new Error("aborted"), { name: "AbortError" }))))
  });
  vm.runInContext(definition, context);
  const request = context.authFetch("https://example.test/login");
  assert.equal(duration, 30000);
  timeout();
  await assert.rejects(request, /did not respond within 30 seconds/);
});
