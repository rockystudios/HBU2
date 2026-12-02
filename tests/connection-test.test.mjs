import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../connection-test.html", import.meta.url), "utf8");
const script = page.match(/<script>([\s\S]*?)<\/script>/)[1];

async function runDiagnostic(loginResponse) {
  const requests = [];
  let handler;
  const button = { addEventListener(_type, callback) { handler = callback; } };
  const output = {};
  const context = vm.createContext({
    document: { querySelector: selector => selector === "#run" ? button : output },
    localStorage: { getItem: () => "", setItem() {} },
    crypto: { randomUUID: () => "12345678-1234-4234-8234-123456789abc" },
    AbortController, setTimeout, clearTimeout, console: { error() {} }, Date, Math,
    fetch: async (url, options) => {
      requests.push({ url, options });
      if (url.endsWith("/functions/v1/send-message")) return loginResponse;
      if (url.endsWith("/rpc/hbu_requests_get")) return new Response('{"rows":[],"staff":false}', { status: 200 });
      if (url.includes("/hbu-gateway/")) return new Response("[]", { status: 200 });
      throw new Error(`Unexpected request: ${url}`);
    }
  });
  vm.runInContext(script, context);
  await handler();
  return { requests, output: output.textContent };
}

test("diagnostic checks the real login and chat routes independently", async () => {
  const result = await runDiagnostic(new Response('{"error":"Wrong username or password"}', { status: 400 }));
  assert.match(result.output, /Account service login: OK/);
  assert.match(result.output, /Supabase chat gateway: OK/);
  assert.match(result.output, /Requests app RPC: OK/);
  assert.equal(result.requests.length, 3);
  const login = result.requests.find(request => request.url.endsWith("/functions/v1/send-message"));
  const body = JSON.parse(login.options.body);
  assert.equal(body.action, "login");
  assert.match(body.username, /^test_/);
  assert.ok(result.requests.some(request => request.url.includes("receiver=eq.everyone")));
});

test("diagnostic surfaces a password-reset backend failure", async () => {
  const result = await runDiagnostic(new Response('{"error":"Could not check password reset status."}', { status: 503 }));
  assert.match(result.output, /Account service login: HTTP 503 — Could not check password reset status/);
});
