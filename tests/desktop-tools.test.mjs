import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const source = await readFile(new URL("../js/desktop-tools.js", import.meta.url), "utf8");

function setup(initial = {}, fetch = async () => { throw new Error("offline"); }) {
  const data = new Map(Object.entries(initial).map(([key, value]) => [key, JSON.stringify(value)]));
  const elements = new Map();
  const revoked = [];
  const body = node();
  body.style.background = "theme";
  function node() {
    return {
      value: "", checked: false, hidden: false, textContent: "", children: [], style: {}, events: {},
      addEventListener(type, fn) { this.events[type] = fn; },
      append(...children) { this.children.push(...children); },
      replaceChildren() { this.children = []; },
      setAttribute() {}, removeAttribute(name) { delete this[name]; },
      getAttribute(name) { return this[name]; }, reset() {}, pause() {}, load() {},
      play() { return Promise.resolve(); }, click() { this.events.click?.(); }, remove() {}
    };
  }
  const document = {
    body,
    getElementById(id) {
      if (!elements.has(id)) elements.set(id, node());
      return elements.get(id);
    },
    createElement: node
  };
  const localStorage = { getItem: key => data.get(key) ?? null, setItem: (key, value) => data.set(key, value) };
  const URLMock = class extends URL {};
  URLMock.createObjectURL = file => `blob:${file.name}`;
  URLMock.revokeObjectURL = url => revoked.push(url);
  const indexedDB = { open() {
    const request = {};
    queueMicrotask(() => { request.error = new Error("unavailable"); request.onerror(); });
    return request;
  } };
  const context = {
    document, localStorage, indexedDB, URL: URLMock, URLSearchParams, AbortSignal,
    crypto: { randomUUID: () => "event-id" }, fetch, Blob, setTimeout, setInterval() {},
    console: { warn() {}, error() {} },
    window: { addEventListener() {} }
  };
  vm.runInNewContext(source, context);
  return { elements, data, body, revoked, get: id => document.getElementById(id), window: context.window };
}
const tick = () => new Promise(resolve => setImmediate(resolve));

test("calendar saves events, shows widget and reports overdue reminders", async () => {
  const app = setup();
  const get = app.get;
  get("calendar-title").value = "Meet up";
  get("calendar-date").value = new Date(Date.now() + 3600000).toISOString().slice(0, 16);
  get("calendar-form").events.submit({ preventDefault() {}, target: { reset() {} } });
  assert.equal(JSON.parse(app.data.get("hbu-calendar-events"))[0].title, "Meet up");
  get("desktop-agenda").checked = true;
  get("desktop-agenda").events.change();
  assert.match(get("widget-agenda").textContent, /Meet up/);
  assert.equal(get("widget-agenda").hidden, false);

  const due = setup({ "hbu-calendar-events": [{ id: "1", title: "Due", when: Date.now() - 1000, reminded: false }] });
  assert.match(due.body.children[0].textContent, /Due/);
  assert.equal(JSON.parse(due.data.get("hbu-calendar-events"))[0].reminded, true);
  await tick();
});

test("music releases selected files on app close", async () => {
  const app = setup();
  const get = app.get;
  get("music-files").events.change({ target: { files: [{ name: "song.mp3" }] } });
  assert.equal(get("music-list").children.length, 1);
  app.window.hbuDesktopTools.close("music-player");
  assert.deepEqual(app.revoked, ["blob:song.mp3"]);
  assert.equal(get("music-list").children.length, 0);
  await tick();
});

test("weather selects a city, saves it, and renders the forecast", async () => {
  const requests = [];
  const app = setup({}, async url => {
    requests.push(url.hostname);
    return { ok: true, json: async () => url.hostname.startsWith("geocoding")
      ? { results: [{ name: "Paris", country: "France", latitude: 48.8, longitude: 2.3 }] }
      : { current: { temperature_2m: 20, apparent_temperature: 19, wind_speed_10m: 7 } } };
  });
  const get = app.get;
  get("weather-city").value = "Paris";
  await get("weather-form").events.submit({ preventDefault() {} });
  get("weather-results").children[0].children[1].click();
  await tick();
  assert.deepEqual(requests, ["geocoding-api.open-meteo.com", "api.open-meteo.com"]);
  assert.match(get("weather-current").textContent, /Paris, France: 20°C/);
  assert.equal(JSON.parse(app.data.get("hbu-weather-location")).name, "Paris, France");
});

test("weather search reports network failures", async () => {
  const app = setup();
  app.get("weather-city").value = "Paris";
  await app.get("weather-form").events.submit({ preventDefault() {} });
  assert.match(app.get("weather-status").textContent, /unavailable/);
});

test("wallpaper and widget choices persist while theme changes are respected", async () => {
  const app = setup();
  app.get("desktop-wallpaper").value = "aurora";
  app.get("desktop-clock").checked = true;
  app.get("desktop-wallpaper").events.change();
  assert.equal(JSON.parse(app.data.get("hbu-desktop-settings")).wallpaper, "aurora");
  assert.equal(app.get("widget-clock").hidden, false);
  app.body.style.background = "new theme";
  app.window.hbuDesktopTools.themeChanged();
  assert.match(app.body.style.background, /linear-gradient/);
  app.get("desktop-wallpaper").value = "theme";
  app.get("desktop-wallpaper").events.change();
  assert.equal(app.body.style.background, "new theme");
  await tick();
});
