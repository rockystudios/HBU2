import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = page.indexOf('    tabLogin.addEventListener("click",');
const end = page.indexOf('    const resetForm = document.querySelector("#reset-form");', start);
assert.ok(start >= 0 && end > start);
const handler = page.slice(start, end);

function setup(response) {
  const callbacks = {};
  const requests = [];
  const authForm = {
    addEventListener(_type, callback) { callbacks.submit = callback; },
    reset() {},
  };
  const tabLogin = { addEventListener() {}, disabled: false };
  const tabSignup = { addEventListener() {}, disabled: false };
  const authUsername = { value: "Alice" };
  const authPassword = { value: "password" };
  const authInviteCode = { value: "HBU-1234567890" };
  const authSubmit = { disabled: false };
  const authProgress = { textContent: "" };
  let gateUpdates = 0;
  let error = "";
  const context = {
    authForm, tabLogin, tabSignup, authUsername, authPassword, authInviteCode, authSubmit, authProgress,
    signupMode: false, account: null, arlingtonProfile: null,
    updateSignupTabVisibility: async () => {},
    setAuthMode: signup => { context.signupMode = signup; },
    clearAuthError() { error = ""; },
    showAuthError(message) { error = message; },
    authFetch: async (_url, options) => { requests.push(JSON.parse(options.body)); return response; },
    supabaseAuthFunctionsUrl: "https://example.test",
    supabaseAnonKey: "test-key",
    hbuDeviceId: () => "test-device",
    window: { setTimeout() {} },
    messageStatus: { textContent: "" },
    saveSession() {}, askNotificationPermission() {},
    showChat() { gateUpdates++; },
    route() {}, startPasswordReset() {}, console: { error() {} },
  };
  vm.runInNewContext(handler, context);
  return {
    context, authForm, authUsername, authPassword, authSubmit, requests,
    submit: () => callbacks.submit({ preventDefault() {} }),
    updates: () => gateUpdates,
    error: () => error,
  };
}

test("the entry gate starts visible, blocks the desktop, and explains invitations", () => {
  assert.match(page, /id="chat-join" class="entry-gate" role="dialog" aria-modal="true"/);
  assert.match(page, /<div id="desktop" inert>/);
  assert.match(page, /HBU is exclusive\. Log in or create an account to continue\./);
  assert.match(page, /Ask an HBU member for one/);
  assert.doesNotMatch(page, /continue as (?:a )?guest/i);
  assert.match(page, /document\.querySelector\("#desktop"\)\.inert = !account/);
  assert.match(page, /function route\(\) \{\s*if \(!account\) return;/);
});

test("failed login stays locked and successful login opens the desktop", async () => {
  const failed = setup(new Response(JSON.stringify({ error: "Wrong username or password" }), { status: 401 }));
  await failed.submit();
  assert.equal(failed.context.account, null);
  assert.equal(failed.updates(), 0);
  assert.match(failed.error(), /Wrong username or password/);

  const passed = setup(Response.json({ username: "Alice" }));
  await passed.submit();
  assert.equal(passed.context.account.username, "Alice");
  assert.equal(passed.updates(), 1);
});

test("existing account recreation prompts for an invite without opening the desktop", async () => {
  const state = setup(new Response(JSON.stringify({
    error: "Re-create your account using the same username and password and an unused invitation code. Your data will be saved.",
  }), { status: 403 }));
  await state.submit();
  assert.equal(state.context.signupMode, true);
  assert.equal(state.context.account, null);
  assert.equal(state.updates(), 0);
  assert.equal(state.authUsername.value, "Alice");
  assert.equal(state.authPassword.value, "password");
  assert.match(state.error(), /unused invitation code/);
});

test("signup sends the invite and stays locked if the code is rejected", async () => {
  const state = setup(new Response(JSON.stringify({ error: "That invitation code is invalid or has already been used" }), { status: 400 }));
  state.context.signupMode = true;
  await state.submit();
  assert.equal(state.requests[0].action, "signup");
  assert.equal(state.requests[0].invite_code, "HBU-1234567890");
  assert.equal(state.context.account, null);
  assert.equal(state.updates(), 0);
  assert.match(state.error(), /invitation code is invalid/);
});

test("saved sessions and password resets are verified before opening the desktop", () => {
  assert.match(page, /savedAccount = account;\s*account = null;\s*saveSession\(\)/);
  assert.match(page, /if \(savedAccount\) \{[\s\S]*?authForm\.requestSubmit\(\)/);
  const reset = page.slice(page.indexOf('resetForm.addEventListener("submit"'), page.indexOf('    const ownerAiForm'));
  assert.match(reset, /hbu_reset_password[\s\S]*?authForm\.requestSubmit\(\)/);
  assert.doesNotMatch(reset, /account = \{/);
});
