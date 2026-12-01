import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const cameraCode = page.slice(page.indexOf("    // ---- Camera ----"), page.indexOf("    const appHooks = {"));

function setup(getUserMedia) {
  const elements = {};
  for (const id of ["video", "photo", "start", "stop", "capture", "download", "status"]) {
    elements[id] = {
      events: {}, hidden: false, disabled: false,
      addEventListener(event, callback) { this.events[event] = callback; },
      removeAttribute(name) { delete this[name]; }
    };
  }
  elements.video.videoWidth = 640;
  elements.video.videoHeight = 480;
  elements.video.play = async () => {};
  const drawCalls = [];
  const document = {
    hidden: false, events: {},
    querySelector: selector => elements[selector.replace("#camera-", "")],
    addEventListener(event, callback) { this.events[event] = callback; },
    createElement(tag) {
      assert.equal(tag, "canvas");
      return {
        getContext: () => ({ drawImage: (...args) => drawCalls.push(args) }),
        toDataURL: () => "data:image/png;base64,photo"
      };
    }
  };
  const window = { events: {}, addEventListener(event, callback) { this.events[event] = callback; } };
  const context = vm.createContext({ document, window, navigator: { mediaDevices: { getUserMedia } }, appOpen: () => true, console: { error() {} } });
  vm.runInContext(cameraCode, context);
  return { elements, document, window, context, drawCalls };
}

function stream() {
  const track = { stopped: false, stop() { this.stopped = true; }, addEventListener(_type, callback) { this.ended = callback; } };
  return { track, getTracks: () => [track], getVideoTracks: () => [track] };
}

test("camera starts on request, captures locally, and stops on close", async () => {
  const camera = stream();
  let constraints;
  const { elements: e, context, drawCalls } = setup(async input => { constraints = input; return camera; });
  await e.start.events.click();
  assert.equal(constraints.video, true);
  assert.equal(constraints.audio, false);
  assert.equal(e.video.srcObject, camera);
  assert.equal(e.capture.disabled, false);
  e.capture.events.click();
  assert.equal(drawCalls.length, 1);
  assert.equal(e.photo.src, "data:image/png;base64,photo");
  assert.equal(e.download.href, e.photo.src);
  assert.equal(e.download.hidden, false);
  vm.runInContext("closeCamera()", context);
  assert.equal(camera.track.stopped, true);
  assert.equal(e.video.srcObject, null);
  assert.equal(e.photo.hidden, true);
  assert.equal(e.download.href, undefined);
});

test("late permission results are stopped after closing or hiding the page", async () => {
  let resolve;
  const camera = stream();
  const { elements: e, document } = setup(() => new Promise(done => { resolve = done; }));
  const pending = e.start.events.click();
  document.hidden = true;
  document.events.visibilitychange();
  resolve(camera);
  await pending;
  assert.equal(camera.track.stopped, true);
  assert.equal(e.video.srcObject, null);
  assert.equal(e.capture.disabled, true);
});

test("permission denial and disconnected camera are surfaced", async () => {
  const denied = setup(async () => { throw Object.assign(new Error("denied"), { name: "NotAllowedError" }); });
  await denied.elements.start.events.click();
  assert.match(denied.elements.status.textContent, /permission was denied/i);
  assert.equal(denied.elements.start.disabled, false);
  const camera = stream();
  const active = setup(async () => camera);
  await active.elements.start.events.click();
  camera.track.ended();
  assert.match(active.elements.status.textContent, /disconnected/i);
  assert.equal(active.elements.capture.disabled, true);
});

test("page hiding stops an active stream and preview playback errors release it", async () => {
  const camera = stream();
  const active = setup(async () => camera);
  await active.elements.start.events.click();
  active.document.hidden = true;
  active.document.events.visibilitychange();
  assert.equal(camera.track.stopped, true);
  assert.equal(active.elements.video.srcObject, null);
  const failedCamera = stream();
  const failed = setup(async () => failedCamera);
  failed.elements.video.play = async () => { throw new Error("playback failed"); };
  await failed.elements.start.events.click();
  assert.equal(failedCamera.track.stopped, true);
  assert.match(failed.elements.status.textContent, /Could not start/);
});

test("camera is registered in the launcher, tools category and close lifecycle", () => {
  assert.match(page, /data-app="camera"/);
  assert.match(page, /tools: \[[^\]]*"camera"/);
  assert.match(page, /if \(name === "camera"\) closeCamera\(\)/);
});
