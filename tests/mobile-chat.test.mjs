import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");

test("the conversation menu opens, closes on Escape, and resets on viewport change", () => {
  const start = page.indexOf("    function setConversationsOpen(open) {");
  const end = page.indexOf('    const settingsLogin', page.indexOf("    function openConvo(", start));
  const handlersEnd = page.indexOf('    const ', start);
  assert.ok(start >= 0 && handlersEnd > start && end > handlersEnd);
  const classes = new Set();
  const handlers = {};
  const button = {
    attributes: {},
    setAttribute(name, value) { this.attributes[name] = value; },
    addEventListener(name, fn) { handlers[name] = fn; },
    focus() { this.focused = true; }
  };
  const context = {
    chatLayout: { classList: {
      toggle(name, on) { on ? classes.add(name) : classes.delete(name); },
      contains(name) { return classes.has(name); }
    } },
    conversationsToggle: button,
    document: { addEventListener(name, fn) { handlers[name] = fn; } },
    mobileQuery: { addEventListener(name, fn) { handlers[name] = fn; } }
  };
  vm.runInNewContext(page.slice(start, handlersEnd), context);
  handlers.click();
  assert.equal(button.attributes["aria-expanded"], "true");
  assert.ok(classes.has("conversations-open"));
  handlers.keydown({ key: "Escape" });
  assert.equal(button.attributes["aria-expanded"], "false");
  assert.ok(button.focused);
  handlers.click();
  handlers.change();
  assert.ok(!classes.has("conversations-open"));
  assert.match(page.slice(page.indexOf("    function openConvo("), end), /setConversationsOpen\(false\)/);
});

test("Enter sends on desktop but leaves a newline on compact screens", () => {
  const start = page.indexOf('    messageText.addEventListener("keydown"');
  const end = page.indexOf("    let queueRunning", start);
  assert.ok(start >= 0 && end > start);
  let handler, submits = 0, prevented = 0;
  const mobileQuery = { matches: false };
  vm.runInNewContext(page.slice(start, end), {
    messageText: { addEventListener(_, fn) { handler = fn; } },
    mobileQuery,
    messageForm: { requestSubmit() { submits++; } }
  });
  const event = { key: "Enter", shiftKey: false, isComposing: false, preventDefault() { prevented++; } };
  handler(event);
  assert.equal(submits, 1);
  assert.equal(prevented, 1);
  mobileQuery.matches = true;
  handler(event);
  assert.equal(submits, 1);
  assert.equal(prevented, 1);
});
