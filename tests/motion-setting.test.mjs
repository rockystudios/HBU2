import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = page.indexOf('    const motionSetting = document.querySelector("#motion-setting");');
const end = page.indexOf("\n    let favorites =", start);
assert.ok(start >= 0 && end > start);
const code = page.slice(start, end);

function setup(saved, reduced) {
  const setting = { value: "", addEventListener(_type, callback) { this.change = callback; } };
  const root = { dataset: {} };
  const writes = [];
  const system = { matches: reduced };
  const context = {
    document: { documentElement: root, querySelector: () => setting },
    window: { matchMedia: () => system },
    readLocal: (_key, fallback) => saved ?? fallback,
    writeLocal: (key, value) => writes.push([key, value])
  };
  vm.runInNewContext(code, context);
  return { setting, root, system, writes, reduce: () => context.shouldReduceMotion() };
}

test("full motion is the default even when the device requests reduced motion", () => {
  const app = setup(undefined, true);
  assert.equal(app.setting.value, "full");
  assert.equal(app.reduce(), false);
});

test("the system option follows device preference changes", () => {
  const app = setup("system", true);
  assert.equal(app.reduce(), true);
  app.system.matches = false;
  assert.equal(app.reduce(), false);
});

test("full and reduced overrides are saved and applied to casino motion", () => {
  const app = setup("full", true);
  assert.equal(app.root.dataset.motion, "full");
  assert.equal(app.reduce(), false);
  app.setting.value = "reduced";
  app.setting.change();
  assert.equal(app.root.dataset.motion, "reduced");
  assert.equal(app.reduce(), true);
  assert.deepEqual(app.writes, [["hbu-motion", "reduced"]]);
  assert.equal(setup("invalid", true).setting.value, "full");
});
