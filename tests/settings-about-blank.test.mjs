import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const script = await readFile(new URL("../js/auto-about-blank.js", import.meta.url), "utf8");
const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const key = "hbu-auto-about-blank-disabled";

function setup({ stored = {}, embedded = false, blocked = false, storageFails = false, tabError = false, closeSucceeds = false } = {}) {
  const store = { ...stored };
  let blockOpen = blocked;
  const elements = {};
  const opened = [];
  const frames = [];
  const icons = [];
  const created = [];
  let closed = false;
  let originalCloseAttempts = 0;
  let focused = false;
  const timers = [];
  const element = id => elements[id] ||= {
    hidden: id === "#chat-join", textContent: "", handlers: {}, open: false,
    addEventListener(type, handler) { this.handlers[type] = handler; },
    click() { this.handlers.click(); },
    showModal() { this.open = true; },
    close() { this.open = false; }
  };
  const doc = {
    documentElement: { style: {} },
    head: { append: item => icons.push(item) },
    body: { style: {}, append: item => { if (item.tag === "iframe") frames.push(item); } },
    createElement: tag => {
      const item = {
        tag, style: {}, handlers: {}, children: [], attributes: {}, open: false,
        addEventListener(type, handler) { this.handlers[type] = handler; },
        setAttribute(name, value) { this.attributes[name] = value; },
        append(...children) { this.children.push(...children); },
        showModal() { this.open = true; },
        close() { this.open = false; }
      };
      created.push(item);
      return item;
    }
  };
  const tab = {
    opener: {},
    get document() { if (tabError) throw new Error("unavailable"); return doc; },
    close() { closed = true; },
    focus() { focused = true; }
  };
  let ready;
  const documentHandlers = {};
  const win = {
    location: { href: "https://example.com/HBU2/index.html?mode=1#games" },
    matchMedia: () => ({ matches: false }),
    open: (...args) => { opened.push(args); return blockOpen ? null : tab; },
    close() { originalCloseAttempts++; if (closeSucceeds) this.closed = true; },
    setTimeout(handler) { timers.push(handler); },
    addEventListener(type, handler) { this[type] = handler; }
  };
  win.top = embedded ? {} : win;
  const ctx = {
    window: win,
    navigator: { userAgent: "desktop" },
    document: {
      querySelector: id => id === 'link[rel="icon"]' ? { href: "https://example.com/HBU2/assets/logo.jpg" } : element(id),
      addEventListener: (type, handler) => {
        if (type === "DOMContentLoaded") ready = handler;
        else documentHandlers[type] = handler;
      }
    },
    localStorage: {
      getItem: name => { if (storageFails) throw new Error("blocked"); return store[name] ?? null; },
      setItem: (name, value) => { if (storageFails) throw new Error("blocked"); store[name] = value; },
      removeItem: name => { if (storageFails) throw new Error("blocked"); delete store[name]; }
    },
    console: { error() {}, warn() {} }
  };
  vm.runInNewContext(script, ctx);
  ready();
  return {
    element, store, opened, frames, icons, created, tab, win,
    closed: () => closed, originalCloseAttempts: () => originalCloseAttempts, focused: () => focused,
    allowPopup: () => { blockOpen = false; },
    runTimers: () => { while (timers.length) timers.shift()(); },
    clickPage: ({ trusted = true, settingsControl = false } = {}) => documentHandlers.click({
      isTrusted: trusted, target: { closest: () => settingsControl ? {} : null }
    })
  };
}

test("opens automatically by default with the current URL in an about:blank frame", () => {
  const t = setup();
  assert.deepEqual(t.opened[0], ["about:blank", "_blank"]);
  assert.equal(t.frames[0].src, "https://example.com/HBU2/index.html?mode=1#games");
  assert.equal(t.frames[0].allowFullscreen, true);
  assert.equal(t.icons[0].href, "https://example.com/HBU2/assets/logo.jpg");
  assert.equal(t.tab.opener, null);
  assert.equal(t.focused(), true);
  assert.equal(t.originalCloseAttempts(), 0);
  assert.equal(t.element("#auto-blank-status").textContent, "Auto open is on in this browser.");
  const reminder = t.created.find(item => item.tag === "dialog");
  assert.equal(reminder.open, false);
  assert.match(reminder.children[1].textContent, /closing the previous HBU tab/i);
  assert.match(reminder.children[1].textContent, /Keep this about:blank tab open/i);
  assert.equal(reminder.children[2].tag, "form");
  assert.equal(reminder.children[2].method, "dialog");
  assert.equal(reminder.children[2].children[0].type, "submit");
  t.frames[0].handlers.load();
  assert.equal(t.originalCloseAttempts(), 1);
  assert.equal(reminder.open, false);
  t.runTimers();
  assert.equal(reminder.open, true);
});

test("does not automatically open inside an iframe or when disabled", () => {
  assert.equal(setup({ embedded: true }).opened.length, 0);
  const t = setup({ stored: { [key]: "1" } });
  assert.equal(t.opened.length, 0);
  assert.match(t.element("#auto-blank-toggle").textContent, /^Enable/);
  t.element("#about-blank-button").click();
  assert.equal(t.opened.length, 1);
});

test("disable requires confirmation, persists, and can be re-enabled", () => {
  const t = setup({ embedded: true });
  t.element("#auto-blank-toggle").click();
  assert.equal(t.element("#auto-blank-confirm").open, true);
  t.element("#auto-blank-no").click();
  assert.equal(t.store[key], undefined);
  assert.match(t.element("#auto-blank-toggle").textContent, /^Disable/);
  t.element("#auto-blank-toggle").click();
  t.element("#auto-blank-yes").click();
  assert.equal(t.store[key], "1");
  assert.equal(setup({ stored: t.store }).opened.length, 0);
  t.element("#auto-blank-toggle").click();
  assert.equal(t.store[key], undefined);
  assert.equal(setup({ stored: t.store }).opened.length, 1);
});

test("blocked and failed pop-ups report errors and retain the original page", () => {
  const blocked = setup({ blocked: true });
  assert.match(blocked.element("#auto-blank-status").textContent, /pop-up blocked/i);
  blocked.clickPage();
  assert.equal(blocked.opened.length, 2);
  blocked.allowPopup();
  blocked.clickPage();
  assert.equal(blocked.opened.length, 3);
  blocked.clickPage();
  assert.equal(blocked.opened.length, 4);
  const failed = setup({ tabError: true });
  assert.equal(failed.closed(), true);
  assert.match(failed.element("#auto-blank-status").textContent, /could not open/i);
  failed.clickPage();
  assert.equal(failed.opened.length, 1);
  assert.equal(blocked.originalCloseAttempts(), 0);
  assert.equal(failed.originalCloseAttempts(), 0);
});

test("retry uses real clicks only and leaves settings accessible", () => {
  const t = setup({ blocked: true });
  t.clickPage({ trusted: false });
  t.clickPage({ settingsControl: true });
  assert.equal(t.opened.length, 1);
  t.element("#auto-blank-toggle").click();
  t.element("#auto-blank-yes").click();
  t.clickPage();
  assert.equal(t.opened.length, 1);
  assert.equal(t.store[key], "1");
});

test("login screen interactions do not trigger about:blank retries", () => {
  const t = setup({ blocked: true });
  t.element("#chat-join").hidden = false;
  t.clickPage();
  assert.equal(t.opened.length, 1);
  t.element("#chat-join").hidden = true;
  t.clickPage();
  assert.equal(t.opened.length, 2);
});

test("clicks on the original page open another tab after a successful opening", () => {
  const t = setup();
  t.clickPage();
  t.clickPage();
  assert.equal(t.opened.length, 3);
  assert.equal(t.created.filter(item => item.tag === "dialog").length, 3);
  t.element("#auto-blank-toggle").click();
  t.element("#auto-blank-yes").click();
  t.clickPage();
  assert.equal(t.opened.length, 3);
});

test("manual failure while automatic opening is disabled does not arm click retries", () => {
  const t = setup({ stored: { [key]: "1" }, blocked: true });
  t.element("#about-blank-button").click();
  t.clickPage();
  assert.equal(t.opened.length, 1);
  assert.match(t.element("#auto-blank-status").textContent, /pop-up blocked/i);
});

test("does not close the original when the new tab has already closed", () => {
  const t = setup();
  t.tab.closed = true;
  t.frames[0].handlers.load();
  assert.equal(t.originalCloseAttempts(), 0);
  t.runTimers();
  assert.equal(t.created.find(item => item.tag === "dialog").open, false);
});

test("does not show the reminder when the original tab closes", () => {
  const t = setup({ closeSucceeds: true });
  t.frames[0].handlers.load();
  t.runTimers();
  assert.equal(t.originalCloseAttempts(), 1);
  assert.equal(t.created.find(item => item.tag === "dialog").open, false);
});

test("manual opening inside an embedded HBU does not close its parent tab", () => {
  const t = setup({ embedded: true });
  t.element("#about-blank-button").click();
  assert.equal(t.focused(), true);
  t.frames[0].handlers.load();
  assert.equal(t.originalCloseAttempts(), 0);
  assert.equal(t.created.find(item => item.tag === "dialog").open, true);
});

test("pop-up help opens from settings", () => {
  const t = setup({ blocked: true });
  const dialog = t.element("#auto-blank-help-dialog");
  t.element("#auto-blank-settings-help").click();
  assert.equal(dialog.open, true);
  t.element("#auto-blank-help-close").click();
  assert.equal(dialog.open, false);
  t.clickPage({ settingsControl: true });
  assert.equal(t.opened.length, 1);
  assert.match(page, /Your browser controls pop-up permissions/);
  assert.match(page, /site settings and allow pop-ups for this site/);
});

test("storage errors are reported without claiming the setting was changed", () => {
  const t = setup({ embedded: true, storageFails: true });
  assert.match(t.element("#auto-blank-status").textContent, /could not read/i);
  t.element("#auto-blank-toggle").click();
  t.element("#auto-blank-yes").click();
  assert.match(t.element("#auto-blank-status").textContent, /could not save/i);
  assert.match(t.element("#auto-blank-toggle").textContent, /^Disable/);
});

test("settings follow changes from other tabs and the old about:blank announcement is removed", () => {
  const t = setup({ embedded: true });
  t.win.storage({ key, newValue: "1" });
  assert.match(t.element("#auto-blank-toggle").textContent, /^Enable/);
  t.win.storage({ key: null, newValue: null });
  assert.match(t.element("#auto-blank-toggle").textContent, /^Disable/);
  assert.doesNotMatch(page, /whats-new-about-blank|Added about:blank/);
  assert.match(page, /src="js\/auto-about-blank\.js"/);
  assert.match(page, /id="auto-blank-confirm"/);
  assert.doesNotMatch(page, /id="auto-blank-notice"/);
});
