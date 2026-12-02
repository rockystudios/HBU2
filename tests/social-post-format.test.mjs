import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = page.indexOf("    function formatSocialPost(text)");
const end = page.indexOf("\n    async function", start);
assert.ok(start >= 0 && end > start);
const context = vm.createContext({});
vm.runInContext(page.slice(start, end) + "\nthis.format = formatSocialPost;", context);
const format = context.format;

test("formats first and last words and long interior words", () => {
  assert.equal(format("hello AND welcome to the world"), "Hello aND Welcome to the World");
  assert.equal(format("ONE"), "ONE");
  assert.equal(format("...hello, hi!"), "...Hello, Hi!");
  assert.equal(format(""), "");
});

test("preserves URLs, punctuation, and the rest of each word", () => {
  assert.equal(format("try https://Example.com/myFile and iPhone today!"), "Try https://Example.com/myFile and IPhone Today!");
  assert.equal(format("42 déjà vu 123"), "42 Déjà Vu 123");
});

test("social post display and submission use the formatter", () => {
  assert.match(page, /body\.textContent = formatSocialPost\(post\.body\)/);
  assert.match(page, /p_body: formatSocialPost\(\$\("#soc-text"\)\.value\)/);
  assert.match(page, /isGame \? formatSocialPost\(pubEls\.name\.value\.trim\(\)\)/);
});
