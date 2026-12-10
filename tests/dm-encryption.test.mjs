import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";
import { webcrypto } from "node:crypto";

const source = await readFile(new URL("../assets/dm-crypto.js", import.meta.url), "utf8");
const database = new Map();

async function rpc(name, args) {
  const username = String(args.p_username || "").toLowerCase();
  if (name === "hbu_dm_key_get") return database.has(username) ? [database.get(username)] : [];
  if (name === "hbu_dm_key_set") {
    const existing = database.get(username);
    if (existing && JSON.stringify(existing.public_jwk) !== JSON.stringify(args.p_public_jwk)) {
      throw new Error("public key replacement rejected");
    }
    database.set(username, {
      public_jwk: args.p_public_jwk,
      wrapped_private: args.p_wrapped_private,
      salt: args.p_salt
    });
    return null;
  }
  if (name === "hbu_dm_public_key") {
    const row = database.get(String(args.p_other || "").toLowerCase());
    if (!row) throw new Error("no public key");
    return row.public_jwk;
  }
  throw new Error("Unexpected RPC: " + name);
}

function client({ secureContext = true, cryptoApi = webcrypto } = {}) {
  const window = { isSecureContext: secureContext };
  if (cryptoApi) window.crypto = cryptoApi;
  const context = {
    window,
    btoa,
    atob,
    TextEncoder,
    TextDecoder,
    console
  };
  if (cryptoApi) context.crypto = cryptoApi;
  vm.runInNewContext(source, context);
  return window.HBUDmCrypto;
}

const alice = { username: "alice", password: "alice-strong-test-password" };
const bob = { username: "bob", password: "bob-strong-test-password" };

test("two accounts can encrypt and decrypt one-to-one DMs", async () => {
  const aliceCrypto = client();
  const bobCrypto = client();
  assert.equal(await aliceCrypto.prepare(alice, rpc), true);
  assert.equal(await bobCrypto.prepare(bob, rpc), true);

  const original = "Hello Bob — this is private 🔐";
  const envelope = await aliceCrypto.encryptFor(original, "bob", alice, rpc);
  assert.ok(envelope.startsWith("HBU_E2EE_V1:"));
  assert.equal(envelope.includes(original), false);

  const [received] = await bobCrypto.decryptForRows(
    [{ user: "alice", message: envelope, created_at: new Date().toISOString() }],
    "bob",
    "alice",
    bob,
    rpc
  );
  assert.equal(received.message, original);
  assert.equal(received.encrypted, true);

  const reply = "Hi Alice!";
  const replyEnvelope = await bobCrypto.encryptFor(reply, "alice", bob, rpc);
  const [replyReceived] = await aliceCrypto.decryptForRows(
    [{ user: "bob", message: replyEnvelope }],
    "alice",
    "bob",
    alice,
    rpc
  );
  assert.equal(replyReceived.message, reply);
});

test("the private key is stored only as a password-wrapped package", async () => {
  const row = database.get("alice");
  assert.ok(row);
  assert.equal(typeof row.public_jwk.d, "undefined");
  assert.equal(typeof row.wrapped_private, "string");
  assert.equal(row.wrapped_private.includes('"d"'), false);
});

test("tampered ciphertext and a wrong password do not reveal plaintext", async () => {
  const aliceCrypto = client();
  const encrypted = await aliceCrypto.encryptFor("secret", "bob", alice, rpc);
  const tampered = encrypted.slice(0, -2) + "AA";
  const bobCrypto = client();
  const [bad] = await bobCrypto.decryptForRows([{ user: "alice", message: tampered }], "bob", "alice", bob, rpc);
  assert.equal(bad.decryptError, true);
  assert.match(bad.message, /Could not decrypt/);

  const wrongPasswordClient = client();
  const wrongPassword = { username: "bob", password: "incorrect-password" };
  const [locked] = await wrongPasswordClient.decryptForRows(
    [{ user: "alice", message: encrypted }],
    "bob",
    "alice",
    wrongPassword,
    rpc
  );
  assert.equal(locked.decryptError, true);
});

test("pre-encryption messages remain visibly marked as plaintext history", async () => {
  const cryptoClient = client();
  const [old] = await cryptoClient.decryptForRows(
    [{ user: "alice", message: "old message" }],
    "bob",
    "alice",
    bob,
    rpc
  );
  assert.equal(old.legacyPlaintext, true);
  assert.match(old.message, /Old message/);
});


test("insecure pages report that encrypted DMs require HTTPS", async () => {
  const insecureClient = client({ secureContext: false, cryptoApi: null });
  await assert.rejects(
    insecureClient.encryptFor("private message", "bob", alice, rpc),
    /requires HTTPS/i
  );

  const [locked] = await insecureClient.decryptForRows(
    [{ user: "alice", message: "HBU_E2EE_V1:AAAA" }],
    "bob",
    "alice",
    bob,
    rpc
  );
  assert.equal(locked.decryptError, true);
  assert.match(locked.message, /requires HTTPS/i);
});
