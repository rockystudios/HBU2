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

test("the platform spans the whole world so the player lands anywhere", () => {
  const { run } = game();
  run("startGame(); player.x = 5000; player.y = RUNWAY.y - 30; player.angle = Math.PI / 2; player.speed = 5; player.onGround = false; keys.w = false; updatePlane(player); updatePlane(player); updatePlane(player); updatePlane(player); updatePlane(player); updatePlane(player)");
  assert.equal(run("player.onGround && player.y === RUNWAY.y - 14"), true);
});

test("tanks stay on the platform and shoot at the player", () => {
  const { run } = game();
  run("startGame(); tanks = [makeTank(player.x + 400)]; tanks[0].fire = 0; player.y = RUNWAY.y - 200; updateTank(tanks[0])");
  assert.equal(run("shells.length"), 1);
  run("for (let i = 0; i < 60; i++) updateTank(tanks[0])");
  assert.equal(run("tanks[0].x < player.x + 400"), true);
});

test("destroying a tank awards two kills and the tank later returns", () => {
  const { run } = game();
  run("startGame(); tanks = [makeTank(1000)]; damageTank(tanks[0], TANK_HP, 'player')");
  assert.equal(run("player.kills"), 2);
  assert.equal(run("tanks[0].hp"), 0);
  run("for (let i = 0; i < 601; i++) updateTank(tanks[0])");
  assert.equal(run("tanks[0].hp === TANK_HP"), true);
});

test("player bullets damage tanks", () => {
  const { run } = game();
  run("startGame(); planes = [player]; tanks = [makeTank(1000)]; bullets = [{ x: 1000, y: RUNWAY.y - 14 * TANK_SCALE, vx: 0, vy: 0, owner: 'player', damage: 20, life: 5 }]; update()");
  assert.equal(run("tanks[0].hp === TANK_HP - 20"), true);
});

test("tanks are heavily armored and their shells kill the player in two hits", () => {
  const { run } = game();
  run("startGame(); player.effects = {}; shells = [{ x: player.x, y: player.y, vx: 0, vy: 0, life: 5 }]; update()");
  assert.equal(run("player.hp"), 50);
  run("shells = [{ x: player.x, y: player.y, vx: 0, vy: 0, life: 5 }]; update()");
  assert.equal(run("player.hp"), 0);
  assert.equal(run("TANK_HP >= 500 && TANK_SCALE >= 2"), true);
});

test("a tank shell aimed at a grounded player hits it", () => {
  const { run } = game();
  run("startGame(); player.effects = {}; tanks = [makeTank(player.x + 500)]; tanks[0].fire = 0; updateTank(tanks[0]); for (let i = 0; i < 80; i++) update()");
  assert.equal(run("player.hp < 100"), true);
});

test("planes attack nearby planes normally and prioritize whoever last hit them", () => {
  const { run } = game();
  run("startGame(); planes = planes.slice(0, 3); pickups = []; const npc = planes[1], other = planes[2]; npc.x = 1000; npc.y = 1000; npc.angle = 0; npc.speed = 0; npc.effects = {}; other.x = 1200; other.y = 1000; player.x = 1000; player.y = 1400");
  run("updatePlane(planes[1])");
  assert.equal(run("bullets.length"), 1);
  assert.equal(run("bullets[0].owner"), run("planes[1].id"));
  assert.equal(run("planes[1].aggro"), null);
  run("damage(planes[1], 5, 'player')");
  assert.equal(run("planes[1].aggro"), "player");
  run("planes[1].angle = 0; updatePlane(planes[1])");
  assert.ok(run("planes[1].angle") > 0);
  run("damage(planes[1], 5, planes[2].id)");
  assert.equal(run("planes[1].aggro"), run("planes[2].id"));
  run("planes[1].x = 1000; planes[1].y = 1000; planes[1].angle = 0; planes[1].fire = 0; bullets = []; updatePlane(planes[1])");
  assert.equal(run("bullets.length"), 1);
});

test("planes return to normal combat when an attacker dies or gets too far away", () => {
  const { run } = game();
  run("startGame(); planes = planes.slice(0, 3); pickups = []; planes[1].x = 1000; planes[1].y = 1000; planes[1].effects = {}; planes[2].x = 1200; planes[2].y = 1000; player.x = 1000; player.y = 1400; damage(planes[1], 5, 'player'); player.hp = 0; planes[1].angle = 0; planes[1].fire = 0; updatePlane(planes[1])");
  assert.equal(run("planes[1].aggro"), null);
  assert.equal(run("bullets.length"), 1);
  run("player.hp = 100; player.x = 1000 + AGGRO_RANGE + 200; player.y = 1000; damage(planes[1], 5, 'player'); planes[1].x = 1000; planes[1].y = 1000; planes[1].angle = 0; planes[1].fire = 0; bullets = []; updatePlane(planes[1])");
  assert.equal(run("planes[1].aggro"), null);
  assert.equal(run("bullets.length"), 1);
});

test("team planes retaliate against enemies but never target teammates", () => {
  const { run } = game();
  run("startGame(); mode = 'teams'; planes = planes.slice(0, 4); pickups = []; planes[1].team = 'red'; planes[2].team = 'blue'; planes[3].team = 'red'; player.team = 'blue'; planes[1].x = 1000; planes[1].y = 1000; planes[1].angle = 0; planes[1].effects = {}; planes[2].x = 1200; planes[2].y = 1000; planes[3].x = 1010; planes[3].y = 1000; player.x = 1000; player.y = 1400; updatePlane(planes[1])");
  assert.equal(run("bullets.length"), 1);
  run("damage(planes[1], 5, 'player'); planes[1].angle = 0; updatePlane(planes[1])");
  assert.ok(run("planes[1].angle") > 0);
  run("planes[1].aggro = planes[3].id; planes[1].x = 1000; planes[1].y = 1000; planes[1].angle = 0; planes[1].fire = 0; bullets = []; updatePlane(planes[1])");
  assert.equal(run("planes[1].aggro"), null);
  assert.equal(run("bullets.length"), 1);
});

test("tanks with a fractional fire timer still fire at a nearby player", () => {
  const { run } = game();
  run("startGame(); planes = [player]; tanks = [makeTank(player.x + 500)]; tanks[0].fire = 40.37; let made = 0; for (let i = 0; i < 200; i++) { const n = shells.length; update(); if (shells.length > n) made++; }");
  assert.equal(run("made > 0"), true);
});
