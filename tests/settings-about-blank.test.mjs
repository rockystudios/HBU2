import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = page.indexOf('    document.querySelector("#about-blank-button").addEventListener');
const end = page.indexOf("    function renderBlocked()", start);
assert.ok(start >= 0 && end > start);

function setup(tab) {
  let click;
  const notices = [];
  const opened = [];
  const context = {
    document: { querySelector: () => ({ addEventListener: (_, handler) => { click = handler; } }) },
    window: {
      location: { href: "https://example.com/HBU2/index.html?mode=1#games" },
      open: (...args) => { opened.push(args); return tab; }
    },
    showToast: message => notices.push(message),
    console: { error() {} }
  };
  vm.runInNewContext(page.slice(start, end), context);
  return { click, notices, opened };
}

test("about:blank opens the current HBU URL in a full-page iframe", () => {
  const children = [];
  const frame = { style: {} };
  const tab = {
    opener: {},
    document: {
      documentElement: { style: {} },
      body: { style: {}, append: child => children.push(child) },
      createElement: tag => { assert.equal(tag, "iframe"); return frame; }
    }
  };
  const app = setup(tab);
  app.click();
  assert.deepEqual(app.opened[0], ["about:blank", "_blank"]);
  assert.equal(frame.src, "https://example.com/HBU2/index.html?mode=1#games");
  assert.equal(frame.allowFullscreen, true);
  assert.equal(children[0], frame);
  assert.equal(tab.opener, null);
  assert.deepEqual(app.notices, []);
});

test("about:blank reports blocked pop-ups", () => {
  const app = setup(null);
  app.click();
  assert.match(app.notices[0], /pop-up blocked/i);
});

test("about:blank reports setup errors and closes the failed tab", () => {
  let closed = false;
  const tab = { get document() { throw new Error("unavailable"); }, close() { closed = true; } };
  const app = setup(tab);
  app.click();
  assert.equal(closed, true);
  assert.match(app.notices[0], /could not open/i);
});
