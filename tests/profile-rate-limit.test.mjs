import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const gateway = await readFile(new URL("../supabase/functions/hbu-gateway/index.ts", import.meta.url), "utf8");
const start = gateway.indexOf("function getRouteLimit(");
const end = gateway.indexOf("\nasync function checkLimit(", start);
assert.ok(start >= 0 && end > start);
const definition = gateway.slice(start, end).replace(
  "function getRouteLimit(path: string, method: string, body: Uint8Array | null)",
  "function getRouteLimit(path, method, body)"
);
const context = vm.createContext({ TextDecoder });
vm.runInContext(definition, context);
const limit = (path, method = "POST") => context.getRouteLimit(`/rest/v1/rpc/${path}`, method, null);

test("profile reads use a dedicated bounded network and device limit", () => {
  for (const name of ["hbu_social_profile", "hbu_profile_followers"]) {
    const bucket = limit(name);
    assert.equal(bucket.name, "profile_read");
    assert.equal(bucket.ip, 240);
    assert.equal(bucket.device, 20);
    assert.equal(bucket.window, 60);
  }
  assert.equal(limit("hbu_social_profile", "GET").name, "rpc");
});

test("unrelated and write RPCs retain their original budgets", () => {
  for (const name of ["hbu_social_post", "hbu_social_follow", "hbu_pet_get"]) {
    const bucket = limit(name);
    assert.equal(bucket.name, "rpc");
    assert.equal(bucket.ip, 30);
    assert.equal(bucket.device, 15);
  }
  assert.equal(limit("hbu_transfer_coins").name, "economy_action");
});

test("profile display reuses cached nameplates and avatars", async () => {
  const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
  const from = page.indexOf("    async function fetchProfile(name)");
  const to = page.indexOf("\n    function openProfiles()", from);
  assert.ok(from >= 0 && to > from);
  const calls = [];
  const profile = vm.createContext({
    rpc: async () => ({ username: "Alice" }),
    walletAuth: () => ({}),
    loadPlates: async force => calls.push(["plates", force]),
    loadAvatars: async force => calls.push(["avatars", force])
  });
  vm.runInContext(page.slice(from, to), profile);
  assert.equal((await profile.fetchProfile("Alice")).username, "Alice");
  assert.deepEqual(calls, [["plates", undefined], ["avatars", undefined]]);
});
