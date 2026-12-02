import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const form = await readFile(new URL("../advertise.html", import.meta.url), "utf8");
const start = form.indexOf("    function readImage(file)");
const end = form.indexOf('    imageInput.addEventListener("change"', start);
assert.ok(start >= 0 && end > start);

function imageProcessor({ fail = false, webp = true } = {}) {
  const calls = [];
  const canvas = {
    getContext: () => ({ drawImage: (...args) => calls.push(args.slice(1)) }),
    toDataURL(type, quality) {
      if (type === "image/webp" && !webp) return "data:image/png;base64,";
      return `data:${type};base64,` + "A".repeat(quality > 0.7 ? 200000 : 1000);
    }
  };
  class FakeImage {
    naturalWidth = 4000;
    naturalHeight = 2000;
    set src(_url) { queueMicrotask(() => fail ? this.onerror() : this.onload()); }
  }
  class FakeReader {
    readAsDataURL(file) { this.result = file.data; queueMicrotask(() => this.onload()); }
  }
  const revoked = [];
  const context = vm.createContext({
    MAX_AD_DATA_URL_LENGTH: 180000,
    Image: FakeImage, FileReader: FakeReader, queueMicrotask,
    document: { createElement: () => canvas },
    URL: { createObjectURL: () => "blob:test", revokeObjectURL: url => revoked.push(url) }
  });
  vm.runInContext(form.slice(start, end) + "\nthis.prepare = prepareAdImage;", context);
  return { prepare: context.prepare, calls, revoked };
}

test("small GIFs stay animated and large images are compressed below the gateway limit", async () => {
  const { prepare, calls, revoked } = imageProcessor();
  const gif = "data:image/gif;base64,R0lGODlh";
  assert.equal(await prepare({ size: 30, data: gif }), gif);
  const result = await prepare({ size: 100000000 });
  assert.match(result, /^data:image\/webp;base64,/);
  assert.ok(result.length <= 180000);
  assert.deepEqual(calls[0], [0, 0, 1200, 600]);
  assert.deepEqual(revoked, ["blob:test"]);
});

test("image conversion falls back to JPEG and reports decode errors", async () => {
  const jpeg = imageProcessor({ webp: false });
  assert.match(await jpeg.prepare({ size: 1000000 }), /^data:image\/jpeg;base64,/);
  const invalid = imageProcessor({ fail: true });
  await assert.rejects(invalid.prepare({ size: 1000000 }), /Could not open that image/);
  assert.deepEqual(invalid.revoked, ["blob:test"]);
});
