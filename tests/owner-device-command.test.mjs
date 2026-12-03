import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { stripTypeScriptTypes } from "node:module";
import vm from "node:vm";

const server = await readFile(new URL("../supabase/functions/send-message/index.ts", import.meta.url), "utf8");
const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = server.indexOf("  device: {");
const end = server.indexOf("  whois: {", start);
assert.ok(start >= 0 && end > start);
const source = stripTypeScriptTypes(`({\n${server.slice(start, end)}\n}).device`);

function setup(users) {
  const calls = [];
  class UserError extends Error {
    constructor(message, status = 400) { super(message); this.status = status; }
  }
  const command = vm.runInNewContext(source, {
    UserError,
    enc: encodeURIComponent,
    likeEscape: text => text.replace(/[_%\\]/g, "\\$&"),
    findAccount: async name => {
      calls.push("lookup");
      const username = Object.keys(users).find(item => item.toLowerCase() === name.toLowerCase());
      return username ? { username } : undefined;
    },
    db: async query => {
      calls.push("db");
      const username = decodeURIComponent(query.match(/username=ilike\.([^&]+)/)[1]).replace(/\\([_%\\])/g, "$1");
      const offset = Number(query.match(/offset=(\d+)/)[1]);
      return users[username].slice(offset, offset + 2).map(device_id => ({ device_id }));
    },
    showLines: lines => ({ lines })
  });
  return { command, calls };
}

test("owner compares all registered device IDs without exposing them", async () => {
  for (const [devices, expected] of [
    [[["id-a", "id-b", "id-shared"], ["id-shared", "id-c"]], "share a registered device ID (true)"],
    [[["id-a"], ["id-b"]], "have no shared registered device IDs (false)"]
  ]) {
    const { command } = setup({ Sigma: devices[0], Rocky: devices[1] });
    const result = await command.run({ staff: "Rocky", rest: ["@sigma", "@rocky"] });
    assert.ok(result.lines[0].includes(expected));
    assert.match(result.lines[1], /browser storage.*not a physical device/i);
    assert.ok(!JSON.stringify(result).includes("id-shared"));
  }
});

test("missing device IDs and unknown usernames do not imply a match", async () => {
  const { command } = setup({ Sigma: [], Rocky: ["id-b"] });
  const result = await command.run({ staff: "rocky", rest: ["sigma", "rocky"] });
  assert.match(result.lines[0], /unavailable/i);
  await assert.rejects(command.run({ staff: "rocky", rest: ["sigma", "nobody"] }), /do not exist/);
  await assert.rejects(command.run({ staff: "rocky", rest: ["sigma"] }), /Usage/);
});

test("non-owner cannot look up users, even if a custom role grants the command", async () => {
  const { command, calls } = setup({ Sigma: ["id-a"], Rocky: ["id-a"] });
  await assert.rejects(command.run({ staff: "moderator", rest: ["sigma", "rocky"] }), error => error.status === 403);
  assert.equal(calls.length, 0);
  assert.match(server, /if \(name === "device"\) return role === "admin";/);
});

test("the browser recognizes the command before posting chat messages", () => {
  const matcher = page.match(/if \((\/\^\\\/\(help\|rules\|poll.*?\/i)\.test\(message\)\)/);
  assert.ok(matcher);
  const regex = vm.runInNewContext(matcher[1]);
  assert.ok(regex.test("/device @sigma @rocky"));
  assert.ok(!regex.test("/devices @sigma @rocky"));
});
