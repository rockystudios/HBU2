import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const start = page.indexOf("    function renderStore(rows) {");
const end = page.indexOf('\n    document.querySelector("#store-search")', start);
assert.ok(start >= 0 && end > start);

function storeFor(username, row) {
  const calls = [];
  function element() {
    return {
      children: [],
      append(...items) { this.children.push(...items); },
      replaceChildren(...items) { this.children = items; },
      addEventListener(_type, handler) { this.click = handler; }
    };
  }
  const storeGrid = element();
  const context = vm.createContext({
    storeGrid, storeNote: element(),
    document: { createElement: element },
    iconNode: element,
    account: username ? { username } : null,
    isOwner: () => username?.toLowerCase() === "rocky",
    isStaff: () => false,
    userApps: new Map(),
    walletAuth: () => ({}),
    window: { confirm: () => { calls.push("confirm"); return true; } },
    rpc: async (name) => { calls.push(name); },
    refreshWallet() {}, loadInstalledApps: async () => {},
    openApp() {}, loadStore() {}
  });
  vm.runInContext(page.slice(start, end) + "\nthis.renderStore = renderStore;", context);
  context.renderStore([row]);
  const buttons = storeGrid.children[0].children[3].children;
  return { button: buttons[0], buttons, calls };
}

const paid = { id: 1, name: "Game", owner: "alice", price: 25, price_per: "day", installs: 0 };

test("Rocky installs games and legacy unclassified entries without a purchase", async () => {
  for (const is_game of [true, null]) {
    const { button, calls } = storeFor("RoCkY", { ...paid, is_game });
    assert.equal(button.textContent, "Install");
    await button.click();
    assert.deepEqual(calls, ["hbu_app_install"]);
  }
});

test("only Rocky sees a Test button for games and legacy entries", () => {
  for (const kind of [true, null]) {
    const { buttons } = storeFor("rocky", { ...paid, is_game: kind });
    assert.ok(buttons.some(button => button.textContent === "Test"));
  }
  for (const [user, kind] of [["alice2", true], ["rocky", false], ["rocky", undefined], [null, true]]) {
    const { buttons } = storeFor(user, { ...paid, is_game: kind });
    assert.ok(!buttons.some(button => button.textContent === "Test"));
  }
});

test("other users and explicitly non-game apps retain the purchase flow", async () => {
  for (const [user, kind] of [["alice2", true], ["rocky", false], ["rocky", undefined]]) {
    const { button, calls } = storeFor(user, { ...paid, is_game: kind });
    assert.match(button.textContent, /^Buy/);
    await button.click();
    assert.deepEqual(calls, ["confirm", "hbu_app_buy"]);
  }
});
