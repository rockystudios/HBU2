import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = page.indexOf("    let ownerGameTestRequest = 0;");
const end = page.indexOf("    async function loadStore()", start);
assert.ok(start >= 0 && end > start);
assert.match(page, /id="owner-game-test-frame"[^>]*sandbox="allow-scripts allow-forms allow-modals allow-pointer-lock"/);

function setup(rpc) {
  const frame = {}, title = {}, note = {}, calls = [];
  const context = vm.createContext({
    account: { username: "Rocky", password: "secret" }, storeNote: note,
    isOwner() { return context.account?.username.toLowerCase() === "rocky"; },
    document: { querySelector: key => key === "#owner-game-test-frame" ? frame : title },
    walletAuth: () => ({ p_username: "Rocky", p_password: "secret" }),
    buildAppDoc: code => code.html,
    openApp: name => calls.push(["open", name]),
    closeApp: name => { calls.push(["close", name]); vm.runInContext("ownerGameTestRequest++", context); frame.srcdoc = ""; },
    rpc
  });
  vm.runInContext(page.slice(start, end) + "\nthis.testStoreGame = testStoreGame;", context);
  return { context, frame, title, note, calls };
}

test("Rocky tests public paid games without buying or installing", async () => {
  const calls = [];
  const { context, frame, title } = setup(async (name, args) => {
    calls.push({ name, args });
    return { code: { html: "game content" } };
  });
  await context.testStoreGame({ id: 5, name: "Fun", is_game: true });
  assert.equal(title.textContent, "Testing: Fun");
  assert.equal(frame.srcdoc, "game content");
  assert.equal(calls.length, 1);
  assert.equal(calls[0].name, "hbu_app_get");
  assert.equal(calls[0].args.p_id, 5);
  assert.equal(calls[0].args.p_draft, false);
});

test("disallowed or failed tests do not install or open the game", async () => {
  let count = 0;
  const { context, frame, note, calls } = setup(async () => { count++; return { locked: true }; });
  await context.testStoreGame({ id: 5, name: "App", is_game: false });
  assert.equal(count, 0);
  context.account.username = "alice";
  await context.testStoreGame({ id: 5, name: "Game", is_game: true });
  assert.equal(count, 0);
  context.account.username = "Rocky";
  await context.testStoreGame({ id: 6, name: "Legacy", is_game: null });
  assert.equal(frame.srcdoc, "");
  assert.match(note.textContent, /locked or unavailable/);
  assert.equal(calls.at(-1)[0], "close");
});

test("a stale test response cannot reopen a closed or superseded window", async () => {
  const pending = [];
  const { context, frame } = setup(() => new Promise(resolve => pending.push(resolve)));
  const first = context.testStoreGame({ id: 1, name: "First", is_game: true });
  const second = context.testStoreGame({ id: 2, name: "Second", is_game: true });
  pending[1]({ code: { html: "second" } });
  await second;
  pending[0]({ code: { html: "first" } });
  await first;
  assert.equal(frame.srcdoc, "second");
  const third = context.testStoreGame({ id: 3, name: "Third", is_game: true });
  context.closeApp("owner-game-test");
  pending[2]({ code: { html: "third" } });
  await third;
  assert.equal(frame.srcdoc, "");
});
