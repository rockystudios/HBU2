import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile, access } from "node:fs/promises";
import vm from "node:vm";
import { buildManifest } from "../scripts/build-games-manifest.mjs";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = page.indexOf("    const games = [");
const end = page.indexOf("    const homeView", start);
assert.ok(start >= 0 && end > start);
const games = vm.runInNewContext(page.slice(start, end) + "\ngames");

test("Game Hub keeps Geo Dash and loads every game from the manifest", async () => {
  const geo = games.find(item => item.id === "geo-dash-webport");
  assert.equal(geo.url, "geo/index.html");
  await access(new URL("../geo/icon.png", import.meta.url));
  assert.match(page, /fetch\("games\/games\.json"/);
  const manifest = JSON.parse(await readFile(new URL("../games/games.json", import.meta.url), "utf8"));
  assert.deepEqual(manifest, { games: await buildManifest() });
  assert.ok(manifest.games.length >= 4);
  for (const game of manifest.games) {
    await access(new URL(`../${game.url}`, import.meta.url));
    if (game.image && !game.image.startsWith("https://")) await access(new URL(`../${game.image}`, import.meta.url));
  }
});

test("manifest script discovers games/<letter>/<game> folders", async () => {
  const { mkdtemp, mkdir, writeFile } = await import("node:fs/promises");
  const { tmpdir } = await import("node:os");
  const root = await mkdtemp(`${tmpdir()}/games-`);
  await mkdir(`${root}/games/z/zig-zag`, { recursive: true });
  await writeFile(`${root}/games/z/zig-zag/index.html`, "<title>Zig Zag</title>");
  await writeFile(`${root}/games/z/zig-zag/cover.png`, "x");
  const result = { games: await buildManifest(root) };
  assert.deepEqual(result.games.map(g => [g.id, g.name, g.url, g.image]), [
    ["zig-zag", "Zig Zag", "games/z/zig-zag/index.html", "games/z/zig-zag/cover.png"],
  ]);
});

test("manifest discovers games in the literal 0-9 folder", async t => {
  const { mkdtemp, mkdir, writeFile, rm } = await import("node:fs/promises");
  const { tmpdir } = await import("node:os");
  const root = await mkdtemp(`${tmpdir()}/games-numeric-`);
  t.after(() => rm(root, { recursive: true, force: true }));
  for (const [folder, slug] of [["0-9", "2048"], ["0-9", "3d-game"], ["other", "ignored"]]) {
    const dir = `${root}/games/${folder}/${slug}`;
    await mkdir(dir, { recursive: true });
    await writeFile(`${dir}/index.html`, `<title>${slug}</title>`);
  }
  await writeFile(`${root}/games/0-9/2048/icon.png`, "image");
  const games = await buildManifest(root);
  assert.deepEqual(games.map(game => game.url), [
    "games/0-9/2048/index.html",
    "games/0-9/3d-game/index.html",
  ]);
  assert.equal(games[0].image, "games/0-9/2048/icon.png");
});

test("Lunamix placeholders use game artwork without overriding real local images", async t => {
  const { mkdtemp, mkdir, writeFile, rm } = await import("node:fs/promises");
  const { tmpdir } = await import("node:os");
  const root = await mkdtemp(`${tmpdir()}/games-artwork-`);
  t.after(() => rm(root, { recursive: true, force: true }));
  for (const [slug, remoteIcon] of [
    ["remote", "https://example.com/art.png"],
    ["local", "https://example.com/art.png"],
    ["missing", ""],
    ["unsafe", "javascript:alert(1)"],
  ]) {
    const dir = `${root}/games/a/${slug}`;
    await mkdir(dir, { recursive: true });
    await writeFile(`${dir}/index.html`, "<title>Game</title>");
    await writeFile(`${dir}/icon.svg`, "<svg><text>LUNAMIX</text></svg>");
    await writeFile(`${dir}/game.json`, JSON.stringify({ icon: "icon.svg", remoteIcon }));
  }
  await writeFile(`${root}/games/a/local/cover.png`, "image");
  const games = await buildManifest(root);
  const images = Object.fromEntries(games.map(game => [game.id, game.image]));
  assert.equal(images.remote, "https://example.com/art.png");
  assert.equal(images.local, "games/a/local/cover.png");
  assert.equal(images.missing, "");
  assert.equal(images.unsafe, "");
});

test("a local cover takes priority over an icon specified in metadata", async t => {
  const { mkdtemp, mkdir, writeFile, rm } = await import("node:fs/promises");
  const { tmpdir } = await import("node:os");
  const root = await mkdtemp(`${tmpdir()}/games-cover-`);
  t.after(() => rm(root, { recursive: true, force: true }));
  const dir = `${root}/games/a/game`;
  await mkdir(dir, { recursive: true });
  await writeFile(`${dir}/index.html`, "<title>Game</title>");
  await writeFile(`${dir}/game.json`, JSON.stringify({ icon: "icon.png" }));
  await writeFile(`${dir}/icon.png`, "icon");
  await writeFile(`${dir}/cover.png`, "cover");
  const [game] = await buildManifest(root);
  assert.equal(game.image, "games/a/game/cover.png");
  await writeFile(`${dir}/game.json`, JSON.stringify({ cover: "art.webp", icon: "icon.png" }));
  await writeFile(`${dir}/art.webp`, "art");
  assert.equal((await buildManifest(root))[0].image, "games/a/game/art.webp");
});

test("live discovery prefers cover art even if an icon appears first", async () => {
  const start = page.indexOf("    async function discoverNewGames(");
  const end = page.indexOf("    async function loadGameManifest()", start);
  assert.ok(start >= 0 && end > start);
  const context = {
    sessionStorage: { getItem: () => null, setItem() {} },
    fetch: async () => ({ ok: true, json: async () => ({ tree: [
      { path: "games/z/example/index.html" },
      { path: "games/z/example/icon.png" },
      { path: "games/z/example/cover.png" },
    ] }) }),
  };
  vm.runInNewContext(page.slice(start, end), context);
  const [game] = await context.discoverNewGames([]);
  assert.equal(game.image, "games/z/example/cover.png");
});

test("Game Hub keeps the existing app and old Game Hub link working", () => {
  assert.match(page, /data-app="arcade" role="dialog" aria-label="Game Hub"/);
  assert.match(page, /"#gamehub": "arcade"/);
  assert.equal((page.match(/id="win-browser"/g) || []).length, 1);
});
