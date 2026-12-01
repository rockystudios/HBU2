import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const source = await readFile(new URL("../proxy/public/app.js", import.meta.url), "utf8");

async function setup({ fail = false } = {}) {
  const form = { addEventListener(_type, callback) { this.submit = callback; } };
  const address = { value: "" };
  const button = { disabled: true };
  const status = {};
  const site = {};
  const elements = { "#browse": form, "#address": address, "#go": button, "#status": status, "#site": site };
  const navigations = [];
  let watch;
  const context = {
    URL,
    document: { querySelector: id => elements[id] },
    console: { error() {} },
    initBootstrap: async () => {
      if (fail) throw new Error("offline");
      return { createFrame: () => ({ go: url => navigations.push(url) }) };
    },
    $scramjetUtils: { UrlWatcherPlugin: class { constructor(callback) { watch = callback; } } }
  };
  vm.runInNewContext(source, context);
  await new Promise(resolve => setImmediate(resolve));
  return { form, address, button, status, navigations, watch };
}

test("navigates valid HTTP addresses and tracks site navigation", async () => {
  const app = await setup();
  assert.equal(app.button.disabled, false);
  app.address.value = "https://example.com/path";
  app.form.submit({ preventDefault() {} });
  assert.deepEqual(app.navigations, ["https://example.com/path"]);
  app.watch("https://example.com/next");
  assert.equal(app.address.value, "https://example.com/next");
  assert.equal(app.status.textContent, "");
});

test("rejects unsafe URLs and reports initialization failure", async () => {
  const app = await setup();
  for (const value of ["javascript:alert(1)", "https://user:pass@example.com/", "not a url"]) {
    app.address.value = value;
    app.form.submit({ preventDefault() {} });
    assert.ok(app.status.textContent);
  }
  assert.deepEqual(app.navigations, []);
  const failed = await setup({ fail: true });
  assert.equal(failed.button.disabled, true);
  assert.match(failed.status.textContent, /Could not start/);
});
