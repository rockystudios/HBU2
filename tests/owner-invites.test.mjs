import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { stripTypeScriptTypes } from "node:module";
import vm from "node:vm";
import { sqlSection } from "./sql-section.mjs";

const page = await readFile(new URL("../index.html", import.meta.url), "utf8");
const edge = await readFile(new URL("../supabase/functions/send-message/index.ts", import.meta.url), "utf8");
const sql = sqlSection("owner-give-invites.sql");
const start = page.indexOf('    const ownerInviteForm = document.querySelector("#owner-invite-form");');
const end = page.indexOf("    async function loadOwnerResets()", start);
assert.ok(start >= 0 && end > start);

function setup(rpc) {
  const button = { disabled: false };
  const form = { addEventListener(_type, fn) { this.submit = fn; }, querySelector() { return button; } };
  const status = { textContent: "" };
  const codes = { children: [], replaceChildren() { this.children = []; }, append(row) { this.children.push(row); } };
  const name = { value: "@alice" };
  const count = { value: "2" };
  const nodes = { "#owner-invite-form": form, "#owner-invite-status": status, "#owner-invite-codes": codes, "#owner-invite-name": name, "#owner-invite-count": count };
  vm.runInNewContext(page.slice(start, end), {
    document: {
      querySelector: key => nodes[key],
      createElement: () => ({ children: [], append(...items) { this.children.push(...items); }, addEventListener() {} }),
    },
    isOwner: () => true,
    account: { username: "Rocky", password: "secret" },
    creds: () => ({ p_username: "Rocky", p_password: "secret" }),
    rpc,
    navigator: {},
  });
  return { form, status, codes, name, count, button, submit: () => form.submit({ preventDefault() {} }) };
}

test("owner can grant and copy multiple newly generated codes without double submission", async () => {
  let resolve;
  const calls = [];
  const state = setup((name, args) => {
    calls.push({ name, args });
    return new Promise(done => { resolve = done; });
  });
  const pending = state.submit();
  await state.submit();
  assert.equal(calls.length, 1);
  assert.equal(calls[0].name, "hbu_owner_give_invites");
  assert.equal(calls[0].args.p_target, "alice");
  assert.equal(calls[0].args.p_count, 2);
  assert.equal(state.button.disabled, true);
  resolve({ username: "Alice", codes: ["HBU-0000000001", "HBU-0000000002"] });
  await pending;
  assert.equal(state.codes.children.length, 2);
  assert.equal(state.codes.children[0].children[0].textContent, "HBU-0000000001");
  assert.match(state.status.textContent, /Gave 2 invitation/);
  assert.equal(state.button.disabled, false);
});

test("invalid inputs and failed requests never claim codes were granted", async () => {
  let calls = 0;
  const state = setup(async () => { calls++; throw new Error("That user does not exist."); });
  state.count.value = "21";
  await state.submit();
  assert.equal(calls, 0);
  assert.match(state.status.textContent, /1 to 20/);
  state.count.value = "2";
  await state.submit();
  assert.equal(calls, 1);
  assert.match(state.status.textContent, /That user does not exist/);
  assert.equal(state.codes.children.length, 0);
  assert.equal(state.button.disabled, false);
});

test("database limits grants to the owner and recipients can see all their codes", () => {
  assert.match(sql, /perform public\.hbu_owner_check\(p_username, p_password\)/i);
  assert.match(sql, /p_count is null or p_count < 1 or p_count > 20/i);
  assert.match(sql, /lower\(username\) = lower\(trim\(p_target\)\) for update/i);
  assert.match(sql, /insert into public\.hbu_invites\(code, inviter_username\) values \(generated_code, target_name\)/i);
  assert.match(edge, /id=gt\.\$\{lastId\}&order=id\.asc&limit=500/);
  assert.doesNotMatch(edge, /invites\.slice\(0, 3\)/);
  assert.match(page, /remaining\.textContent = String\(invites\.length\)/);
});

test("invite listing paginates without hiding extra codes and retains the location check", async () => {
  const start = edge.indexOf('    if (action === "invites_list") {');
  const end = edge.indexOf('    if (action === "load_chat")', start);
  assert.ok(start >= 0 && end > start);
  const source = stripTypeScriptTypes(`(async (req, realName) => { const action = "invites_list"; ${edge.slice(start, end)} })`);
  const requests = [];
  const run = vm.runInNewContext(source, {
    getArlingtonProfile: async () => ({ arlington_check_completed: true, arlington_eligible: true }),
    enc: encodeURIComponent,
    json: value => value,
    db: async query => {
      requests.push(query);
      if (requests.length === 1) return Array.from({ length: 500 }, (_, i) => ({ id: i + 1, code: `code${i + 1}` }));
      return [{ id: 501, code: "code501" }];
    },
  });
  const result = await run({}, "Alice");
  assert.equal(result.invites.length, 501);
  assert.equal(result.remaining, 501);
  assert.match(requests[0], /inviter_username=eq\.Alice.*id=gt\.0/);
  assert.match(requests[1], /id=gt\.500/);

  const denied = vm.runInNewContext(source, {
    getArlingtonProfile: async () => ({ arlington_check_completed: true, arlington_eligible: false }),
    UserError: class UserError extends Error { constructor(message, status) { super(message); this.status = status; } },
    db: async () => { throw new Error("must not query invites"); },
  });
  await assert.rejects(denied({}, "Alice"), error => error.status === 403);
});
