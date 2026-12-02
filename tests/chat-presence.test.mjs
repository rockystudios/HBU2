import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const edge = await readFile(new URL("../supabase/functions/send-message/index.ts", import.meta.url), "utf8");
const start = page.indexOf("    async function hbuPresencePing()");
const end = page.indexOf("    window.setInterval(hbuPresencePing", start);
assert.ok(start >= 0 && end > start);
const definition = page.slice(start, end).replace("let presenceRequestId = 0;", "var presenceRequestId = 0;");

function setup(fetch) {
  const pill = { textContent: "Checking active users…", title: "", dataset: {} };
  const context = vm.createContext({
    account: { username: "Rocky", password: "password" },
    document: { querySelector: () => pill },
    authFetch: fetch,
    hbuDeviceId: () => "device",
    supabaseAuthFunctionsUrl: "https://example.test/functions/v1",
    supabaseAnonKey: "test",
    console: { warn() {} }
  });
  vm.runInContext(definition, context);
  return { context, pill };
}
const response = (body, status = 200) => new Response(JSON.stringify(body), { status });

test("presence sends an authenticated ping and displays the returned count", async () => {
  let request;
  const { context, pill } = setup(async (url, options) => {
    request = { url, body: JSON.parse(options.body) };
    return response({ active_count: 7 });
  });
  await context.hbuPresencePing();
  assert.equal(request.url, "https://example.test/functions/v1/send-message");
  assert.equal(request.body.action, "presence_ping");
  assert.equal(request.body.username, "Rocky");
  assert.equal(pill.textContent, "7 active");
  assert.equal(pill.dataset.presence, "available");
});

test("failures and invalid counts never look like zero active users", async () => {
  for (const fetch of [
    async () => response({ error: "Database unavailable" }, 503),
    async () => response({ active_count: 0 }),
    async () => response({ active_count: null }),
    async () => { throw new Error("Network unavailable"); }
  ]) {
    const { context, pill } = setup(fetch);
    await context.hbuPresencePing();
    assert.equal(pill.textContent, "Active users unavailable");
    assert.equal(pill.dataset.presence, "unavailable");
  }
});

test("old or signed-out requests cannot overwrite newer presence", async () => {
  const requests = [];
  const { context, pill } = setup(() => new Promise(resolve => requests.push(resolve)));
  const first = context.hbuPresencePing();
  const second = context.hbuPresencePing();
  requests[1](response({ active_count: 3 }));
  await second;
  requests[0](response({ active_count: 2 }));
  await first;
  assert.equal(pill.textContent, "3 active");
  const third = context.hbuPresencePing();
  context.account = null;
  requests[2](response({ active_count: 5 }));
  await third;
  assert.equal(pill.textContent, "3 active");
});

test("presence action authenticates and rate-limits before calling only its RPC", () => {
  const start = edge.indexOf("async function handleRequest(");
  const action = edge.indexOf("    if (isPresenceAction) {", start);
  const policy = edge.indexOf("    const isRolePolicyAction", action);
  assert.ok(start >= 0 && action > start && policy > action);
  const auth = edge.slice(start, action);
  assert.match(auth, /isPresenceAction = action === "presence_ping"/);
  assert.match(auth, /rpc\/hbu_login/);
  assert.match(auth, /await enforceDevice\(realName, password, body\.device_id\)/);
  assert.match(auth, /requireRateLimit\(`account:\$\{realName\.toLowerCase\(\)\}`, "hbu_endpoint"/);
  const block = edge.slice(action, policy);
  assert.match(block, /"presence_ping", 15, 60/);
  assert.match(block, /rpc\/hbu_presence_ping/);
  assert.match(block, /Authorization: `Bearer \$\{SERVICE_KEY\}`/);
  assert.match(block, /active_count: count/);
});

test("presence action returns the database count and surfaces RPC failures", async () => {
  const start = edge.indexOf("    if (isPresenceAction) {", edge.indexOf("async function handleRequest("));
  const end = edge.indexOf("    const isRolePolicyAction", start);
  const block = edge.slice(start, end);
  class UserError extends Error {
    constructor(message, status) { super(message); this.status = status; }
  }
  for (const [result, ok] of [[response(4), true], [response({ message: "missing function" }, 404), false]]) {
    let request;
    const context = vm.createContext({
      isPresenceAction: true, realName: "Rocky", password: "password", body: { device_id: "device" },
      SUPABASE_URL: "https://example.test", SERVICE_KEY: "server-key", UserError,
      requireRateLimit: async () => {},
      fetch: async (url, options) => { request = { url, body: JSON.parse(options.body) }; return result; },
      json: data => data, console: { error() {} }
    });
    vm.runInContext(`async function run() { ${block} }`, context);
    if (ok) {
      assert.equal((await context.run()).active_count, 4);
    } else {
      await assert.rejects(context.run(), error => error.status === 503 && /device-security.sql/.test(error.message));
    }
    assert.equal(request.url, "https://example.test/rest/v1/rpc/hbu_presence_ping");
    assert.equal(request.body.p_username, "Rocky");
  }
});
