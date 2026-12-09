import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
function extract(start, end) {
  const a = page.indexOf(start), b = page.indexOf(end, a);
  assert.ok(a >= 0 && b > a);
  return page.slice(a, b);
}
function element() {
  return {
    children: [], hidden: false, textContent: "",
    append(...children) { this.children.push(...children); },
    replaceChildren(...children) { this.children = children; },
    addEventListener(name, callback) { this[name] = callback; },
  };
}
test("notifications persist per account, mark read, open targets, and clear", () => {
  const nodes = Object.fromEntries(["#notification-list", "#badge-notifications", "#notifications-count", "#notifications-dock", "#notifications-clear"].map(key => [key, element()]));
  const store = new Map(), opened = [];
  const c = {
    account: { username: "Alice" }, notificationReady: false, Date,
    document: { querySelector: key => nodes[key], createElement: element },
    readLocal: (key, fallback) => JSON.parse(store.get(key) || JSON.stringify(fallback)),
    writeLocal: (key, value) => { store.set(key, JSON.stringify(value)); return true; },
    openApp: name => opened.push(name), openConvo: name => opened.push(name),
  };
  vm.createContext(c);
  vm.runInContext(extract('    const notificationList =', '\n    notificationReady = true;'), c);
  c.addNotification("New message", "Hello", "bob");
  assert.equal(nodes["#notifications-count"].textContent, "1");
  c.renderNotifications(true);
  assert.equal(nodes["#notifications-count"].textContent, "");
  nodes["#notification-list"].children[0].children.at(-1).click();
  assert.deepEqual(opened, ["chat", "bob"]);
  c.account = { username: "Bob" };
  c.renderNotifications(false);
  assert.equal(nodes["#notification-list"].children[0].textContent, "No notifications yet.");
  c.account = { username: "Alice" };
  c.renderNotifications(false);
  assert.equal(nodes["#notification-list"].children.length, 1);
  nodes["#notifications-clear"].click();
  assert.deepEqual(JSON.parse(store.get("hbu-notifications:alice")), []);
});

test("toast errors and status messages are not saved", () => {
  const notices = [];
  const c = {
    document: { createElement: element },
    toastStack: { children: [], append(toast) { this.children.push(toast); } },
    window: { setTimeout() {} }, addNotification: (...args) => notices.push(args),
  };
  vm.createContext(c);
  vm.runInContext(extract("    let notificationReady = false;", "\n    // Keep in sync"), c);
  vm.runInContext("notificationReady = true", c);
  c.showToast("Wheel ready!");
  c.showToast("Could not send: network error");
  c.showToast("Unexpected backend error", false);
  c.showToast("Loading...");
  assert.equal(notices.length, 1);
  assert.equal(notices[0][1], "Wheel ready!");
});

test("inbox checks detect mentions and DMs even when chat activity was already refreshed", async () => {
  const notices = [];
  let main = [{ user: "bob", message: "old", created_at: "2026-01-01T00:00:00Z" }];
  let inbox = [];
  const c = {
    account: { username: "alice" }, inboxBusy: false, inboxBaseline: false,
    convoActivity: {}, dmPartners: [], groupOnlyPartners: new Set(), partnerLastAt: {}, groupScanAt: {}, groups: {}, groupCache: {},
    currentConvo: "everyone", arlingtonProfile: null,
    adminCall: async () => ({ messages: [...main] }),
    fetchInboxActivity: async () => inbox, mergePartners: names => { c.dmPartners = names; },
    isOwner: () => false, sameUser: (a, b) => a.toLowerCase() === b.toLowerCase(),
    convoKey: name => name.toLowerCase(), parseGroupMessage: () => null,
    isGroupConvo: () => false, isBlocked: () => false,
    mentionsMe: text => text.includes("@alice"), stripEdit: text => text, parseReply: text => ({ body: text }),
    chatNotice: (...args) => notices.push(args), renderConvos() {}, messageStatus: {}, console, Date, Math, Set,
  };
  vm.createContext(c);
  vm.runInContext(extract("    let notificationMainAt = null;", "\n    async function checkSpinReady"), c);
  await c.pollInbox();
  main = [
    { user: "bob", message: "ordinary", created_at: "2026-01-01T00:00:03Z" },
    { user: "bob", message: "hello @alice", created_at: "2026-01-01T00:00:02Z" },
  ];
  inbox = [{ partner: "bob", last_user: "bob", last_message: "private", last_at: "2026-01-01T00:00:04Z" }];
  c.convoActivity = { everyone: { at: Date.parse(main[0].created_at) }, bob: { at: Date.parse(inbox[0].last_at) } };
  await c.pollInbox();
  assert.deepEqual(notices.map(item => item[0]), ["bob mentioned you", "New message from bob"]);
  await c.pollInbox();
  assert.equal(notices.length, 2);
});

test("Rocky receives previously unseen signup notices once", async () => {
  const notices = [], storage = new Map();
  const rows = [
    { user: "mod-bot", message: "NewUser just joined!", created_at: "2026-01-01T00:00:00Z" },
    { user: "mod-bot", message: "Regular message", created_at: "2026-01-01T00:00:01Z" },
  ];
  const c = {
    account: { username: "Rocky" }, inboxBusy: false, inboxBaseline: false,
    convoActivity: {}, dmPartners: [], groupOnlyPartners: new Set(), partnerLastAt: {}, groupScanAt: {}, groups: {}, groupCache: {},
    currentConvo: "everyone", supabaseMessagesUrl: "/messages", supabaseAnonKey: "key",
    fetch: async () => ({ ok: true, json: async () => [] }),
    fetchInboxActivity: async () => [{ partner: "mod-bot", last_at: rows[1].created_at, last_user: "mod-bot", last_message: rows[1].message }],
    fetchPartnerDms: async () => rows, mergePartners: names => { c.dmPartners = names; },
    isOwner: () => true, sameUser: (a, b) => a.toLowerCase() === b.toLowerCase(),
    convoKey: name => name.toLowerCase(), parseGroupMessage: () => null,
    isGroupConvo: () => false, isBlocked: () => false, mentionsMe: () => false,
    readLocal: (key, fallback) => storage.get(key) || fallback,
    writeLocal: (key, value) => storage.set(key, value),
    notify: (...args) => notices.push(args), renderConvos() {}, messageStatus: {}, console, Date, Math, Set,
  };
  vm.createContext(c);
  vm.runInContext(extract("    let notificationMainAt = null;", "\n    async function checkSpinReady"), c);
  await c.pollInbox();
  await c.pollInbox();
  assert.equal(notices.length, 1);
  assert.equal(notices[0][1], "NewUser just joined!");
});


test("@everyone mention notifications only fire once for Arlington main chat users", async () => {
  const notices = [];
  const stamp = seconds => new Date(Date.parse("2026-12-09T20:00:00Z") + seconds * 1000).toISOString();
  let main = [{ user: "alice", message: "older message", created_at: stamp(1) }];
  const c = {
    account: { username: "student" }, inboxBusy: false, inboxBaseline: false,
    arlingtonProfile: { arlington_eligible: true },
    convoActivity: {}, dmPartners: [], groupOnlyPartners: new Set(), partnerLastAt: {}, groupScanAt: {}, groups: {}, groupCache: {},
    currentConvo: "everyone",
    adminCall: async () => ({ messages: [...main] }),
    fetchInboxActivity: async () => [], mergePartners: names => { c.dmPartners = names; },
    isOwner: () => false, sameUser: (a, b) => a.toLowerCase() === b.toLowerCase(),
    convoKey: name => name.toLowerCase(), parseGroupMessage: () => null,
    isGroupConvo: () => false, isBlocked: () => false,
    mentionsMe: text => /@everyone\b/i.test(text), stripEdit: text => text, parseReply: text => ({ body: text }),
    chatNotice: (...args) => notices.push(args), renderConvos() {}, messageStatus: {}, console, Date, Math, Set,
  };
  vm.createContext(c);
  vm.runInContext(extract("    let notificationMainAt = null;", "\n    async function checkSpinReady"), c);

  await c.pollInbox();
  assert.equal(vm.runInContext("notificationMainAt", c), Date.parse(stamp(1)));

  main = [
    { user: "alice", message: "older message", created_at: stamp(1) },
    { user: "Rocky", message: "hello @everyone", created_at: stamp(2) },
  ];
  await c.pollInbox();
  assert.equal(notices.length, 1);
  assert.equal(notices[0][0], "Rocky mentioned you");

  await c.pollInbox();
  assert.equal(notices.length, 1);
  assert.equal(vm.runInContext("notificationMainAt", c), Date.parse(stamp(2)));
});
