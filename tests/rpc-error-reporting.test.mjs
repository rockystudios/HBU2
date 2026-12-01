import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const definition = page.match(/    async function rpc\(fn, args, fetchRequest = fetch\) \{[\s\S]*?\n    \}\n\n    \/\/ The saved password/)[0].replace(/\n\n    \/\/ The saved password$/, "");
const context = vm.createContext({
  supabaseRestUrl: "https://example.test/rest/v1",
  supabaseAnonKey: "test-key",
  hbuDeviceId: () => "device",
  account: null
});
vm.runInContext(definition, context);

test("shared app RPCs report gateway errors instead of a generic status", async () => {
  const fetchRequest = async () => new Response(JSON.stringify({ error: "HBU2 security checks are temporarily unavailable. Please retry shortly." }), { status: 503 });
  await assert.rejects(context.rpc("hbu_wallet", {}, fetchRequest), error =>
    error.status === 503 && error.message === "HBU2 security checks are temporarily unavailable. Please retry shortly.");
});

test("shared app RPCs retain database error messages", async () => {
  const fetchRequest = async () => new Response(JSON.stringify({ message: "Database unavailable" }), { status: 503 });
  await assert.rejects(context.rpc("hbu_social_feed", {}, fetchRequest), /Database unavailable/);
});
