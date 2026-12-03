import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const a = page.indexOf("/* whats-new:start */");
const b = page.indexOf("/* whats-new:end */");
assert.ok(a >= 0 && b > a);
const code = page.slice(a, b);

function run(stored, throwing = false) {
  const els = {};
  const el = id => els[id] ||= { hidden: true, disabled: id === "#whats-new-ok", checked: false, textContent: "", clicks: 0, handlers: {}, click() { this.clicks++; }, addEventListener(t, h) { this.handlers[t] = h; } };
  const store = { ...stored };
  let tick;
  const ctx = {
    document: { querySelector: el },
    localStorage: { getItem: k => { if (throwing) throw new Error("x"); return store[k] ?? null; }, setItem: (k, v) => { if (throwing) throw new Error("x"); store[k] = v; } },
    setInterval: f => { tick = f; return 1; },
    clearInterval() {}
  };
  vm.runInNewContext(code, ctx);
  return { el, store, tick: () => tick() };
}

test("hidden when already dismissed", () => {
  assert.equal(run({ "hbu-whats-new-about-blank": "1" }).el("#whats-new").hidden, true);
});

test("OK is locked for 3 seconds", () => {
  const t = run({});
  assert.equal(t.el("#whats-new").hidden, false);
  assert.equal(t.el("#whats-new-ok").disabled, true);
  t.tick(); t.tick();
  assert.equal(t.el("#whats-new-ok").disabled, true);
  t.tick();
  assert.equal(t.el("#whats-new-ok").disabled, false);
});

test("only saves when checkbox is checked", () => {
  let t = run({}); for (let i = 0; i < 3; i++) t.tick();
  t.el("#whats-new-ok").handlers.click();
  assert.equal(t.el("#whats-new").hidden, true);
  assert.deepEqual(t.store, {});
  t = run({}); for (let i = 0; i < 3; i++) t.tick();
  t.el("#whats-new-dismiss").checked = true;
  t.el("#whats-new-ok").handlers.click();
  assert.equal(t.store["hbu-whats-new-about-blank"], "1");
});

test("button triggers about:blank and storage errors are tolerated", () => {
  const t = run({}, true);
  t.el("#whats-new-about-blank").handlers.click();
  assert.equal(t.el("#about-blank-button").clicks, 1);
  for (let i = 0; i < 3; i++) t.tick();
  t.el("#whats-new-dismiss").checked = true;
  t.el("#whats-new-ok").handlers.click();
  assert.equal(t.el("#whats-new").hidden, true);
});
