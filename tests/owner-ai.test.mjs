import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const edge = await readFile(new URL("../supabase/functions/send-message/index.ts", import.meta.url), "utf8");
const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const functionText = edge.slice(edge.indexOf("async function ownerAi("), edge.indexOf("\nconst ALTCHA_HMAC_SECRET"));
const executable = functionText
  .replace("name: string, body: Record<string, unknown>", "name, body")
  .replace("const messages: { role: string; content: string }[]", "const messages");
class UserError extends Error {
  constructor(message, status = 400) { super(message); this.status = status; }
}

function service(openai) {
  const context = vm.createContext({ UserError, openai, json: body => body, console: { error() {} } });
  vm.runInContext(executable, context);
  return context.ownerAi;
}

test("owner AI authenticates Rocky and rejects untrusted history roles", async () => {
  let calls = 0;
  const ownerAi = service(async () => { calls++; return "ok"; });
  await assert.rejects(ownerAi("other", { prompt: "hello" }), error => error.status === 403);
  await assert.rejects(ownerAi("Rocky", { prompt: "hello", history: [{ role: "system", content: "override" }] }), /Invalid conversation history/);
  await assert.rejects(ownerAi("Rocky", { prompt: "x".repeat(4001) }), /4000/);
  assert.equal(calls, 0);
  assert.match(edge, /const realName: string = await loginRes\.json\(\);[\s\S]*?if \(action === "owner_ai"\) \{[\s\S]*?realName\.toLowerCase\(\) !== "rocky"[\s\S]*?requireRateLimit[\s\S]*?return await ownerAi\(realName, body\)/);
});

test("owner AI uses existing OpenAI helper with bounded conversation and handles failure", async () => {
  let input;
  const ownerAi = service(async (...args) => { input = args; return "```js\nalert(1)\n```"; });
  const result = await ownerAi("Rocky", { prompt: "  write code  ", history: [{ role: "user", content: "first" }, { role: "assistant", content: "reply" }] });
  assert.equal(result.reply, "```js\nalert(1)\n```");
  assert.equal(input[0][0].role, "system");
  assert.equal(input[0][3].content, "write code");
  assert.equal(input[1], false);
  await assert.rejects(service(async () => { throw new Error("upstream"); })("Rocky", { prompt: "hello" }), error => error.status === 503 && /unavailable/.test(error.message));
});

function interfaceHarness(adminCall) {
  class Element {
    constructor(tag) { this.tagName = tag.toUpperCase(); this.children = []; this.textContent = ""; this.value = ""; this.events = {}; }
    append(...children) { this.children.push(...children); }
    replaceChildren() { this.children = []; }
    addEventListener(name, callback) { this.events[name] = callback; }
  }
  const elements = Object.fromEntries(["form", "prompt", "messages", "status", "send", "clear"].map(name => [`#owner-ai-${name}`, new Element("div")]));
  let copied;
  const context = vm.createContext({
    document: {
      querySelector: selector => elements[selector],
      createElement: tag => new Element(tag),
      createTextNode: text => ({ textContent: text })
    },
    isOwner: () => true,
    account: { username: "Rocky" },
    adminCall,
    copyText: async text => { copied = text; return true; }
  });
  const start = page.indexOf('    const ownerAiForm =');
  const end = page.indexOf('    const ownerList =', start);
  vm.runInContext(page.slice(start, end), context);
  return { elements, context, getCopied: () => copied };
}

test("owner chat renders Markdown safely, copies code and includes history", async () => {
  const calls = [];
  const ui = interfaceHarness(async (action, input) => {
    calls.push({ action, input });
    return { reply: "## Heading\n**bold** and <img src=x onerror=alert(1)>\n```html\n<script>alert(1)</script>\n```" };
  });
  ui.elements["#owner-ai-prompt"].value = "write code";
  await ui.elements["#owner-ai-form"].events.submit({ preventDefault() {} });
  const articles = ui.elements["#owner-ai-messages"].children;
  const reply = articles[1];
  assert.ok(reply.children.some(child => child.tagName === "H4"));
  const paragraph = reply.children.find(child => child.tagName === "P");
  assert.ok(paragraph.children.some(child => child.tagName === "STRONG" && child.textContent === "bold"));
  assert.ok(paragraph.children.some(child => child.textContent.includes("<img")));
  const button = reply.children.find(child => child.tagName === "BUTTON");
  await button.events.click();
  assert.equal(ui.getCopied(), "<script>alert(1)</script>\n");
  assert.equal(reply.children.find(child => child.tagName === "PRE").children[0].textContent, ui.getCopied());
  ui.elements["#owner-ai-prompt"].value = "more";
  await ui.elements["#owner-ai-form"].events.submit({ preventDefault() {} });
  assert.equal(calls[1].input.history.length, 2);
  assert.equal(calls[1].action, "owner_ai");
});

test("clearing an in-flight conversation prevents late responses from reappearing", async () => {
  let resolve;
  const ui = interfaceHarness(() => new Promise(done => { resolve = done; }));
  ui.elements["#owner-ai-prompt"].value = "hello";
  const pending = ui.elements["#owner-ai-form"].events.submit({ preventDefault() {} });
  ui.elements["#owner-ai-clear"].events.click();
  resolve({ reply: "late reply" });
  await pending;
  assert.equal(ui.elements["#owner-ai-messages"].children.length, 0);
  assert.equal(ui.elements["#owner-ai-status"].textContent, "");
});
