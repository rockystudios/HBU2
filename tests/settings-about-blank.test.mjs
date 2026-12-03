import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = page.indexOf('    document.querySelector("#about-blank-button").addEventListener');
const end = page.indexOf("    function renderBlocked()", start);
assert.ok(start >= 0 && end > start);

function setup(tab, icon = { href: "https://example.com/HBU2/assets/logo.jpg" }) {
  let click;
  const notices = [];
  const opened = [];
  const context = {
    document: { querySelector: selector => selector === 'link[rel="icon"]' ? icon : ({ addEventListener: (_, handler) => { click = handler; } }) },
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
  const icons = [];
  const icon = {};
  const tab = {
    opener: {},
    document: {
      documentElement: { style: {} },
      head: { append: child => icons.push(child) },
      body: { style: {}, append: child => children.push(child) },
      createElement: tag => tag === "link" ? icon : frame
    }
  };
  const app = setup(tab);
  app.click();
  assert.deepEqual(app.opened[0], ["about:blank", "_blank"]);
  assert.equal(frame.src, "https://example.com/HBU2/index.html?mode=1#games");
  assert.equal(frame.allowFullscreen, true);
  assert.equal(children[0], frame);
  assert.equal(icons.length, 1);
  assert.equal(icon.rel, "icon");
  assert.equal(icon.href, "https://example.com/HBU2/assets/logo.jpg");
  assert.equal(tab.opener, null);
  assert.deepEqual(app.notices, []);
});

test("about:blank still opens when the original page has no favicon", () => {
  const frame = { style: {} };
  const tab = { document: {
    documentElement: { style: {} },
    body: { style: {}, append() {} },
    createElement: () => frame
  } };
  const app = setup(tab, null);
  app.click();
  assert.equal(frame.src, "https://example.com/HBU2/index.html?mode=1#games");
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
