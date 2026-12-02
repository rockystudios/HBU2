import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const page = await readFile(new URL("../games/p/platformer/index.html", import.meta.url), "utf8");
const coop = [...page.matchAll(/^\{"name":"[^\n]*"coop":true[^\n]*$/gm)].map(m => JSON.parse(m[0].replace(/,$/, "")));

test("multiplayer has many valid co-op levels", () => {
  assert.ok(coop.length >= 9);
  for (const level of coop) {
    assert.equal(level.grid.length, 18);
    assert.ok(level.grid.every(row => row.length === 32), level.name);
    assert.equal(level.grid.flat().filter(t => t === 9).length, 1, level.name);
    assert.equal(level.grid.flat().filter(t => t === 8).length, 1, level.name);
    assert.ok(level.grid.flat().filter(t => t === 5).length >= 2, level.name);
    assert.equal(level.grid[level.player2Spawn.r][level.player2Spawn.c], 0, level.name);
  }
});

test("online sync runs fast without overlapping requests", () => {
  assert.match(page, /const ONLINE_SYNC_MS=50;/);
  assert.match(page, /onlineSyncBusy/);
});

test("co-op goal advances once both players have touched it, without a coin gate", () => {
  const fn = page.slice(page.indexOf("function advanceOnlineLevel"), page.indexOf("function hasAtLeastHalfCoins"));
  assert.match(fn, /onlineOther\?\.finished/);
  assert.doesNotMatch(fn, /hasAtLeastHalfCoins/);
});
