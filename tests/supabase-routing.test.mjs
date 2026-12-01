import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const root = new URL("../", import.meta.url);
const [home, ads, survival] = await Promise.all([
  readFile(new URL("index.html", root), "utf8"),
  readFile(new URL("advertise.html", root), "utf8"),
  readFile(new URL("apps/hbu-survival/index.html", root), "utf8")
]);
const project = "https://xvkjvuxhawlljakfkllu.supabase.co";
const gateway = `${project}/functions/v1/hbu-gateway`;

test("main site ignores an old Cloudflare preference for account and chat requests", () => {
  const declarations = home.match(/    const supabaseProjectUrl = [\s\S]*?    const supabaseMessagesUrl = [^\n]+/)[0];
  const context = vm.createContext({ localStorage: { getItem: () => "true" } });
  const routes = vm.runInContext(`${declarations}\n[supabaseAuthFunctionsUrl, supabaseRestUrl, supabaseFunctionsUrl, supabaseMessagesUrl]`, context);
  assert.deepEqual(Array.from(routes), [
    `${project}/functions/v1`, `${gateway}/rest/v1`,
    `${gateway}/functions/v1`, `${gateway}/rest/v1/messages`
  ]);
  assert.doesNotMatch(home, /owner-cloudflare-required|schooogle\.workers\.dev/);
});

test("ad submissions and survival multiplayer use the Supabase gateway", () => {
  assert.ok(ads.includes(`const gatewayUrl = "${gateway}"`));
  assert.ok(survival.includes(`const HBU_GATEWAY_URL = "${gateway}"`));
  assert.match(ads, /gatewayUrl \+ "\/functions\/v1\/send-message"/);
  assert.match(survival, /HBU_GATEWAY_URL}\/rest\/v1\/rpc\/hbu_survival_sync/);
});
