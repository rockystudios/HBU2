import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const source = await readFile(new URL("../supabase/functions/send-message/index.ts", import.meta.url), "utf8");
const prompt = source.slice(source.indexOf("const BOT_PROMPT ="), source.indexOf("const BOT_COOLDOWN_MS"));
const reply = source.slice(source.indexOf("async function botReply("), source.indexOf("function describeDuration("));
assert.ok(prompt.startsWith("const BOT_PROMPT =") && reply.startsWith("async function botReply("));

test("mod-bot has broad HBU help context and avoids guessing", () => {
  for (const feature of ["HBU Survival", "HBU Social", "Voice Rooms", "Game Hub", "Settings", "App Store"]) {
    assert.ok(prompt.includes(feature), feature);
  }
  assert.match(prompt, /do not invent facts/i);
  assert.match(prompt, /not end-to-end encrypted/i);
});

function setup(openai, botPost) {
  const context = { openai, botPost, console: { error() {} } };
  vm.runInNewContext(`${prompt}\n${reply.replace("username: string, text: string", "username, text")}`, context);
  return context;
}

test("mod-bot forwards HBU questions and posts the answer", async () => {
  let request;
  const posts = [];
  const bot = setup(async (...args) => { request = args; return "Use Settings to block a user."; }, async message => posts.push(message));
  await bot.botReply("Sam", "@mod-bot how do I block someone?");
  assert.match(request[0][0].content, /HBU2/);
  assert.match(request[0][1].content, /how do I block someone\?/);
  assert.equal(posts[0], "@Sam Use Settings to block a user.");
});

test("mod-bot tells users when its answer is unavailable", async () => {
  for (const result of [async () => "", async () => { throw new Error("offline"); }]) {
    const posts = [];
    const bot = setup(result, async message => posts.push(message));
    await bot.botReply("Sam", "@mod-bot where is Settings?");
    assert.match(posts[0], /couldn't answer right now/i);
  }
});
