import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const script = page.match(/<script>\s*(\(\(\) => \{\s*function coverHiddenTab\(\)[\s\S]*?\}\)\(\);)\s*<\/script>/)?.[1];
assert.ok(script);

function setup(hidden = false) {
  const classes = new Set();
  const documentEvents = {};
  const windowEvents = {};
  const document = {
    hidden,
    fullscreenElement: null,
    documentElement: { classList: {
      add: name => classes.add(name),
      toggle: (name, value) => value ? classes.add(name) : classes.delete(name)
    } },
    addEventListener: (event, handler) => { documentEvents[event] = handler; },
    exitFullscreen: async () => { document.exits++; },
    exits: 0
  };
  vm.runInNewContext(script, {
    document,
    window: { addEventListener: (event, handler) => { windowEvents[event] = handler; } },
    console
  });
  return { document, classes, documentEvents, windowEvents };
}

test("tab visibility adds and removes the privacy cover", () => {
  const app = setup();
  assert.equal(app.classes.has("hbu-tab-hidden"), false);
  app.document.hidden = true;
  app.documentEvents.visibilitychange();
  assert.equal(app.classes.has("hbu-tab-hidden"), true);
  app.document.hidden = false;
  app.documentEvents.visibilitychange();
  assert.equal(app.classes.has("hbu-tab-hidden"), false);
  assert.match(page, /html\.hbu-tab-hidden::after\s*\{[^}]*background:\s*#fff\s+url\(["']assets\/privacy\.png["']\)\s+center\s*\/\s*cover\s+no-repeat/);
});

test("initially hidden tabs and restored pages update the cover", () => {
  const app = setup(true);
  assert.equal(app.classes.has("hbu-tab-hidden"), true);
  app.document.hidden = false;
  app.windowEvents.pageshow();
  assert.equal(app.classes.has("hbu-tab-hidden"), false);
  app.windowEvents.pagehide();
  assert.equal(app.classes.has("hbu-tab-hidden"), true);
  app.windowEvents.pageshow();
  assert.equal(app.classes.has("hbu-tab-hidden"), false);
});

test("leaving a fullscreen game exits fullscreen so the cover can appear", () => {
  const app = setup();
  app.document.fullscreenElement = {};
  app.document.hidden = true;
  app.documentEvents.visibilitychange();
  assert.equal(app.classes.has("hbu-tab-hidden"), true);
  assert.equal(app.document.exits, 1);
});
