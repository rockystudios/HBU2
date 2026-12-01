import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const html = await readFile(new URL("../games/b/bitplanes2/index.html", import.meta.url), "utf8");
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];

function game() {
  const labels = [];
  const ellipses = [];
  const context2d = new Proxy({ fillText: text => labels.push(text), ellipse: (...args) => ellipses.push(args) }, {
    get(target, key) { return key in target ? target[key] : () => {}; },
    set(target, key, value) { target[key] = value; return true; }
  });
  const elements = {
    gameCanvas: { width: 1060, height: 650, getContext: () => context2d },
    setup: {}, pilotForm: {}, gameMode: { value: "normal" }, teamLabel: {},
    pilotName: { value: "Pilot" }, pilotColor: { value: "#123456" }, pilotTeam: { value: "blue" }
  };
  for (const element of Object.values(elements)) element.addEventListener = () => {};
  const context = vm.createContext({
    document: { getElementById: id => elements[id] },
    window: { addEventListener() {} }, requestAnimationFrame() {},
    Math, Set, console
  });
  vm.runInContext(script, context);
  return { run: code => vm.runInContext(code, context), labels, ellipses };
}

test("player starts and respawns on the runway and can take off", () => {
  const { run } = game();
  run("startGame()");
  assert.equal(run("player.onGround && player.speed === 0 && player.y === RUNWAY.y - 14"), true);
  run("keys.w = true; for (let i = 0; i < 30; i++) updatePlane(player)");
  assert.equal(run("player.onGround"), true);
  run("keys.a = true; updatePlane(player)");
  assert.equal(run("!player.onGround && player.y < RUNWAY.y - 14"), true);
  run("player.hp = 0; player.respawn = 1; updatePlane(player)");
  assert.equal(run("player.onGround && player.speed === 0 && player.y === RUNWAY.y - 14"), true);
  run("player.x = W - 1; player.y = H - 1; player.angle = Math.PI / 4; player.speed = 4; player.onGround = false; keys.w = false; keys.a = false; updatePlane(player)");
  assert.equal(run("player.x < 10 && player.y < 10"), true);
});

test("leaderboard includes the player's true rank outside the top eight", () => {
  const { run, labels } = game();
  run("startGame(); planes.slice(1).forEach((p, i) => { p.kills = 20 - i; }); drawHUD()");
  assert.ok(labels.some(label => /^17 Pilot\s+0 \/ 0$/.test(label)));
});

test("planes use the original silhouette while retaining the chosen body color", () => {
  const { run, ellipses } = game();
  run("startGame(); planeDrawing(player)");
  assert.ok(ellipses.some(args => args[2] === 22 && args[3] === 6.5));
  assert.equal(run("player.color"), "#123456");
});

test("explosions create and expire original multicolored particles and shockwaves", () => {
  const { run } = game();
  run("startGame(); explosion(player.x, player.y, 1.5)");
  assert.equal(run("shockwaves.length"), 1);
  assert.equal(run("particles.length"), 54);
  assert.equal(run("particles.every(p => ['#ffffff', '#fff275', '#ff9f1c', '#e71d36', '#333333'].includes(p.color))"), true);
  run("planes = []; for (let i = 0; i < 60; i++) update()");
  assert.equal(run("shockwaves.length"), 0);
  assert.equal(run("particles.length"), 0);
});
