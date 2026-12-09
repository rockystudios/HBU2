import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { Script } from "node:vm";

const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");

test("all inline JavaScript in index.html parses", () => {
  const scriptPattern = /<script\b([^>]*)>([\s\S]*?)<\/script\s*>/gi;
  const blocks = [...html.matchAll(scriptPattern)].filter(([, attributes, body]) => {
    if (!body.trim() || /\bsrc\s*=/.test(attributes)) return false;
    const type = attributes.match(/\btype\s*=\s*["']?([^\s"'>]+)/i)?.[1];
    return !type || type === "text/javascript" || type === "application/javascript";
  });
  assert.ok(blocks.length > 0, "expected inline scripts in index.html");
  for (const [index, match] of blocks.entries()) {
    assert.doesNotThrow(
      () => new Script(match[2], { filename: "index.html inline script " + (index + 1) }),
      "inline script " + (index + 1) + " should parse"
    );
  }
});

test("HbuOS includes locally saved desktop customization controls", () => {
  for (const id of [
    "app-search",
    "desktop-icon-size",
    "desktop-show-labels",
    "desktop-page-select",
    "desktop-page-add",
    "desktop-preset-save",
    "desktop-preset-load",
    "desktop-widget-panel"
  ]) {
    assert.ok(html.includes('id="' + id + '"'), "missing #" + id);
  }
  assert.ok(html.includes("hbu-desktop-layout-v1"));
  assert.ok(html.includes("hbu-desktop-layout-presets-v1"));
  assert.ok(html.includes("data-widget-toggle="));
  assert.ok(html.includes('addEventListener("dragstart"'));
  assert.ok(html.includes('addEventListener("contextmenu"'));
});
