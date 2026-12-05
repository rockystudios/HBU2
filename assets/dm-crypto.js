(() => {
  "use strict";
  const PREFIX = "HBU_E2EE_V1:";
  const encoder = new TextEncoder();
  const decoder = new TextDecoder();
  const bytesToB64 = bytes => {
    let binary = "";
    for (const byte of bytes) binary += String.fromCharCode(byte);
    return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
  };
  const b64ToBytes = value => {
    const base = value.replace(/-/g, "+").replace(/_/g, "/");
    const padded = base + "=".repeat((4 - base.length % 4) % 4);
    return Uint8Array.from(atob(padded), char => char.charCodeAt(0));
  };
  const random = length => crypto.getRandomValues(new Uint8Array(length));
  const derivePasswordKey = async (password, salt) => {
    const material = await crypto.subtle.importKey("raw", encoder.encode(password), "PBKDF2", false, ["deriveKey"]);
    return crypto.subtle.deriveKey(
      { name: "PBKDF2", salt, iterations: 600000, hash: "SHA-256" },
      material, { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]
    );
  };
  const wrapPrivate = async (privateJwk, password) => {
    const salt = random(16);
    const iv = random(12);
    const key = await derivePasswordKey(password, salt);
    const ciphertext = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, encoder.encode(JSON.stringify(privateJwk)));
    return { salt: bytesToB64(salt), wrapped: bytesToB64(new Uint8Array([...iv, ...new Uint8Array(ciphertext)])) };
  };
  const unwrapPrivate = async (wrapped, salt, password) => {
    const data = b64ToBytes(wrapped);
    if (data.length < 30) throw new Error("Your encrypted DM key is damaged.");
    const key = await derivePasswordKey(password, b64ToBytes(salt));
    const plain = await crypto.subtle.decrypt({ name: "AES-GCM", iv: data.slice(0, 12) }, key, data.slice(12));
    return JSON.parse(decoder.decode(plain));
  };
  let unlocked = null;
  let owner = "";
  const publicKeyCache = new Map();
  async function unlock(account, rpc) {
    if (unlocked && owner.toLowerCase() === account.username.toLowerCase()) return;
    if (!crypto?.subtle) throw new Error("This browser does not support secure DM encryption. Update your browser.");
    const rows = await rpc("hbu_dm_key_get", { p_username: account.username, p_password: account.password });
    const row = Array.isArray(rows) ? rows[0] : null;
    if (row) {
      try {
        const privateJwk = await unwrapPrivate(row.wrapped_private, row.salt, account.password);
        unlocked = await crypto.subtle.importKey("jwk", privateJwk, { name: "ECDH", namedCurve: "P-256" }, false, ["deriveBits"]);
        owner = account.username;
        return;
      } catch {
        throw new Error("Your DM encryption key could not be unlocked. This can happen after a password reset. Your old encrypted DMs cannot be recovered without the original key.");
      }
    }
    const pair = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]);
    const publicJwk = await crypto.subtle.exportKey("jwk", pair.publicKey);
    const privateJwk = await crypto.subtle.exportKey("jwk", pair.privateKey);
    const packageData = await wrapPrivate(privateJwk, account.password);
    await rpc("hbu_dm_key_set", {
      p_username: account.username,
      p_password: account.password,
      p_public_jwk: publicJwk,
      p_wrapped_private: packageData.wrapped,
      p_salt: packageData.salt
    });
    unlocked = await crypto.subtle.importKey("jwk", privateJwk, { name: "ECDH", namedCurve: "P-256" }, false, ["deriveBits"]);
    owner = account.username;
    publicKeyCache.set(account.username.toLowerCase(), publicJwk);
  }
  async function getPublicKey(other, account, rpc) {
    const key = other.toLowerCase();
    if (publicKeyCache.has(key)) return publicKeyCache.get(key);
    const publicJwk = await rpc("hbu_dm_public_key", {
      p_username: account.username, p_password: account.password, p_other: other
    });
    if (!publicJwk || publicJwk.kty !== "EC" || publicJwk.crv !== "P-256" || publicJwk.d) {
      throw new Error("That person's public encryption key is invalid.");
    }
    publicKeyCache.set(key, publicJwk);
    return publicJwk;
  }
  async function sharedAesKey(other, account, rpc) {
    await unlock(account, rpc);
    const publicJwk = await getPublicKey(other, account, rpc);
    const peer = await crypto.subtle.importKey("jwk", publicJwk, { name: "ECDH", namedCurve: "P-256" }, false, []);
    const secret = await crypto.subtle.deriveBits({ name: "ECDH", public: peer }, unlocked, 256);
    const names = [account.username.toLowerCase(), other.toLowerCase()].sort();
    const salt = await crypto.subtle.digest("SHA-256", encoder.encode("HBU-DM-v1:" + names.join(":")));
    const material = await crypto.subtle.importKey("raw", secret, "HKDF", false, ["deriveKey"]);
    return crypto.subtle.deriveKey(
      { name: "HKDF", hash: "SHA-256", salt, info: encoder.encode("HBU one-to-one DM encryption v1") },
      material, { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]
    );
  }
  async function encrypt(message, other, account, rpc) {
    const key = await sharedAesKey(other, account, rpc);
    const iv = random(12);
    const cipher = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, encoder.encode(message));
    return PREFIX + bytesToB64(encoder.encode(JSON.stringify({ v: 1, iv: bytesToB64(iv), data: bytesToB64(new Uint8Array(cipher)) })));
  }
  async function decryptRows(rows, me, other, rpc) {
    const output = [];
    for (const row of rows) {
      if (typeof row.message !== "string" || !row.message.startsWith(PREFIX)) {
        output.push({ ...row, message: "🔓 Old message (sent before DM encryption): " + row.message, legacyPlaintext: true });
        continue;
      }
      try {
        const peer = row.user.toLowerCase() === me.toLowerCase() ? other : row.user;
        const key = await sharedAesKey(peer, accountRef, rpc);
        const payload = JSON.parse(decoder.decode(b64ToBytes(row.message.slice(PREFIX.length))));
        if (payload.v !== 1) throw new Error("Unsupported encrypted message version");
        const plain = await crypto.subtle.decrypt({ name: "AES-GCM", iv: b64ToBytes(payload.iv) }, key, b64ToBytes(payload.data));
        output.push({ ...row, message: decoder.decode(plain), encrypted: true });
      } catch (error) {
        output.push({ ...row, message: "🔒 Could not decrypt this message on this device.", decryptError: true });
      }
    }
    return output;
  }
  let accountRef = null;
  async function encryptFor(message, other, account, rpc) {
    accountRef = account;
    return encrypt(message, other, account, rpc);
  }
  async function decryptForRows(rows, me, other, account, rpc) {
    accountRef = account;
    return decryptRows(rows, me, other, rpc);
  }
  async function rewrapForPassword(newPassword, account, rpc) {
    if (!unlocked || owner.toLowerCase() !== account.username.toLowerCase()) return;
    const privateJwk = await crypto.subtle.exportKey("jwk", unlocked);
    const publicJwk = await getPublicKey(account.username, account, rpc).catch(async () => {
      const row = await rpc("hbu_dm_key_get", { p_username: account.username, p_password: account.password });
      return Array.isArray(row) ? row[0]?.public_jwk : null;
    });
    if (!publicJwk) throw new Error("Could not load your public DM key.");
    const packageData = await wrapPrivate(privateJwk, newPassword);
    await rpc("hbu_dm_key_set", {
      p_username: account.username, p_password: newPassword, p_public_jwk: publicJwk,
      p_wrapped_private: packageData.wrapped, p_salt: packageData.salt
    });
  }
  async function prepare(account, rpc) {
    try { await unlock(account, rpc); return true; }
    catch (error) { console.warn("Could not prepare this account's DM encryption key.", error); return false; }
  }
  function lock() { unlocked = null; owner = ""; accountRef = null; publicKeyCache.clear(); }
  window.HBUDmCrypto = { prepare, encryptFor, decryptForRows, rewrapForPassword, lock, isEncrypted: value => typeof value === "string" && value.startsWith(PREFIX) };
})();