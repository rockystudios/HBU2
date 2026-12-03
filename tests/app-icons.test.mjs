import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const markup = page.slice(page.indexOf('<nav class="app-grid"'), page.indexOf("</nav>", page.indexOf('<nav class="app-grid"')));
const logoStart = page.indexOf("    const APP_LOGOS = {");
const logoEnd = page.indexOf("    function emojiImg(", logoStart);
assert.ok(logoStart >= 0 && logoEnd > logoStart);

test("every built-in app has image artwork instead of an emoji glyph", () => {
  const glyphs = new Map();
  for (const match of markup.matchAll(/<button class="app-icon"[^>]*data-app="([^"]+)"[^>]*>[\s\S]*?<span class="app-glyph[^"]*"[^>]*>([\s\S]*?)<\/span>/g)) {
    glyphs.set(match[1], { html: match[2], images: [] });
  }
  assert.ok(glyphs.size >= 30);
  const document = {
    createElement: () => ({}),
    querySelector(selector) {
      const id = selector.match(/data-app="([^"]+)"/)[1];
      assert.ok(glyphs.has(id), `no app glyph for ${id}`);
      return { prepend: image => glyphs.get(id).images.push(image) };
    }
  };
  vm.runInNewContext(page.slice(logoStart, logoEnd), { document, encodeURIComponent });
  for (const [id, glyph] of glyphs) {
    assert.doesNotMatch(glyph.html, /\p{Extended_Pictographic}/u, `${id} still uses an emoji`);
    assert.equal(glyph.images.length, 1, `${id} should have one logo`);
    const image = glyph.images[0];
    assert.equal(image.alt, "");
    assert.match(decodeURIComponent(image.src), /^data:image\/svg\+xml;utf8,<svg [\s\S]*<\/svg>$/);
  }
});
