import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile, access } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = page.indexOf("    const games = [");
const end = page.indexOf("    const homeView", start);
assert.ok(start >= 0 && end > start);
const games = vm.runInNewContext(page.slice(start, end) + "\ngames");

test("Game Hub includes the three games with local game links and images", async () => {
  for (const [id, url, image] of [
    ["geo-dash-webport", "geo/index.html", "geo/icon.png"],
    ["neon-pulse", "games/p/platformer/index.html", "assets/game-covers/neon-pulse.png"],
    ["bitplanes-2", "games/b/bitplanes2/index.html", "assets/game-covers/bitplanes-2.png"],
  ]) {
    const game = games.find(item => item.id === id);
    assert.ok(game, id);
    assert.equal(game.url, url);
    assert.equal(game.image, image);
    await access(new URL(`../${url}`, import.meta.url));
    await access(new URL(`../${image}`, import.meta.url));
  }
});

test("Game Hub keeps the existing app and old Game Hub link working", () => {
  assert.match(page, /data-app="arcade" role="dialog" aria-label="Game Hub"/);
  assert.match(page, /"#gamehub": "arcade"/);
  assert.equal((page.match(/id="win-browser"/g) || []).length, 1);
});
