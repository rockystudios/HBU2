import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const definition = page.match(/    async function rpc\(fn, args, fetchRequest = fetch\) \{[\s\S]*?\n    \}\n\n    \/\/ The saved password/)[0].replace(/\n\n    \/\/ The saved password$/, "");
const formatter = page.match(/    function sqlAppError\(error, label, migration\) \{[\s\S]*?\n    \}/)[0];
const context = vm.createContext({
  supabaseRestUrl: "https://example.test/rest/v1",
  supabaseAnonKey: "test-key",
  hbuDeviceId: () => "device",
  account: null,
  AbortController,
  setTimeout,
  clearTimeout
});
vm.runInContext(definition, context);
vm.runInContext(formatter, context);

test("shared app RPCs report gateway errors instead of a generic status", async () => {
  const fetchRequest = async () => new Response(JSON.stringify({ error: "HBU2 security checks are temporarily unavailable. Please retry shortly." }), { status: 503 });
  await assert.rejects(context.rpc("hbu_wallet", {}, fetchRequest), error =>
    error.status === 503 && error.message === "HBU2 security checks are temporarily unavailable. Please retry shortly.");
});

test("shared app RPCs retain database error messages", async () => {
  const fetchRequest = async () => new Response(JSON.stringify({ message: "Database unavailable" }), { status: 503 });
  await assert.rejects(context.rpc("hbu_social_feed", {}, fetchRequest), /Database unavailable/);
});

test("only missing schema-cache RPCs suggest a migration", async () => {
  const missing = async () => new Response(JSON.stringify({ code: "PGRST202", message: "Could not find the function in the schema cache" }), { status: 404 });
  await assert.rejects(context.rpc("hbu_requests_get", {}, missing), error => {
    assert.match(context.sqlAppError(error, "requests", "supabase/more-apps.sql"), /schema cache/);
    return error.code === "PGRST202";
  });
  const gateway = async () => new Response(JSON.stringify({ error: "Gateway route not found." }), { status: 404 });
  await assert.rejects(context.rpc("hbu_requests_get", {}, gateway), error => {
    assert.equal(context.sqlAppError(error, "requests", "supabase/more-apps.sql"), "Could not load requests: Gateway route not found.");
    return true;
  });
});

test("network failures report connection problems, not missing SQL", async () => {
  await assert.rejects(context.rpc("hbu_requests_get", {}, async () => { throw new TypeError("Failed to fetch"); }), error => {
    assert.match(context.sqlAppError(error, "requests", "supabase/more-apps.sql"), /Cannot reach the HBU service/);
    return true;
  });
});

test("stalled requests stop loading and warn that an operation may have completed", async () => {
  const original = context.setTimeout;
  context.setTimeout = callback => original(callback, 0);
  try {
    const stalled = (_url, { signal }) => new Promise((_resolve, reject) => {
      signal.addEventListener("abort", () => reject(new DOMException("Aborted", "AbortError")));
    });
    await assert.rejects(context.rpc("hbu_requests_get", {}, stalled), /did not respond within 30 seconds.*may have completed/);
  } finally {
    context.setTimeout = original;
  }
});

test("gateway token mismatches are reported as gateway problems", async () => {
  const fetchRequest = async () => new Response(JSON.stringify({ code: "HBU_GATEWAY_REQUIRED", message: "HBU2 gateway authorization required" }), { status: 403 });
  await assert.rejects(context.rpc("hbu_requests_get", {}, fetchRequest), error => {
    assert.match(context.sqlAppError(error, "requests", "supabase/more-apps.sql"), /gateway token/);
    return error.code === "HBU_GATEWAY_REQUIRED";
  });
});
