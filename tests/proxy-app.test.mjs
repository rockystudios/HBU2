import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const source = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = source.indexOf("    const proxyOriginInput =");
const end = source.indexOf('\n    document.querySelector("#proxy-config").addEventListener', start);
assert.ok(start !== -1 && end !== -1);

function setup(value, saved = true) {
  const input = { value };
  const status = {};
  const frame = {};
  const elements = { "#proxy-origin": input, "#proxy-config-status": status, "#proxy-frame": frame };
  let stored;
  const context = {
    URL, location: { origin: "https://hbu.example" },
    document: { querySelector: id => elements[id] },
    readLocal: () => value,
    writeLocal: (key, data) => { stored = [key, data]; return saved; }
  };
  vm.runInNewContext(source.slice(start, end) + "\nthis.connect = connectProxy;", context);
  return { ...context, input, status, frame, get stored() { return stored; } };
}

test("connects and saves a separate HTTPS proxy origin", () => {
  const app = setup("https://proxy.example/");
  app.connect();
  assert.equal(app.frame.src, "https://proxy.example/");
  assert.deepEqual(app.stored, ["hbu-proxy-origin", "https://proxy.example"]);
});

test("rejects unsafe proxy addresses without loading or storing them", () => {
  for (const value of ["https://hbu.example", "http://proxy.example", "https://user:pass@proxy.example", "https://proxy.example/path", "not a url"]) {
    const app = setup(value);
    app.connect();
    assert.equal(app.frame.src, undefined, value);
    assert.equal(app.stored, undefined, value);
    assert.ok(app.status.textContent, value);
  }
});

test("allows local testing and reports storage failure", () => {
  const app = setup("http://localhost:3030", false);
  app.connect();
  assert.equal(app.frame.src, "http://localhost:3030/");
  assert.match(app.status.textContent, /could not be saved/);
});
