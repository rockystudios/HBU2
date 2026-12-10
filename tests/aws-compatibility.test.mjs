import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { Script, runInNewContext } from "node:vm";

const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
const signupSql = readFileSync(new URL("../supabase/signup-announcements.sql", import.meta.url), "utf8");

test("all inline JavaScript in index.html parses", () => {
  const scriptPattern = /<script\b([^>]*)>([\s\S]*?)<\/script\s*>/gi;
  const blocks = [...html.matchAll(scriptPattern)].filter(([, attributes, body]) => {
    if (!body.trim() || /\bsrc\s*=/.test(attributes)) return false;
    const type = attributes.match(/\btype\s*=\s*["']?([^\s"'>]+)/i)?.[1];
    return !type || type === "text/javascript" || type === "application/javascript";
  });
  assert.ok(blocks.length > 0, "expected inline scripts in index.html");
  for (const [index, match] of blocks.entries()) {
    assert.doesNotThrow(
      () => new Script(match[2], { filename: "index.html inline script " + (index + 1) }),
      "inline script " + (index + 1) + " should parse"
    );
  }
});

test("the AWS HTTP website entry redirects to HTTPS before the crypto script loads", () => {
  const redirect = html.indexOf('const awsWebsiteHost = "hbu2.s3-website.us-east-2.amazonaws.com"');
  const crypto = html.indexOf('<script src="assets/dm-crypto.js"></script>');
  assert.ok(redirect >= 0, "missing AWS HTTPS redirect");
  assert.ok(crypto > redirect, "redirect must execute before DM crypto loads");
  assert.ok(html.includes('location.replace(secureHome.href)'));
  assert.ok(html.includes('https://rockystudios.github.io/hbu3/'));
});

test("new-account join notices are added to main chat only", () => {
  const start = html.indexOf("    function mergeJoinAnnouncements(");
  const end = html.indexOf("\n    // Command help", start);
  assert.ok(start >= 0 && end > start, "join announcement helpers must exist");
  const helpers = html.slice(start, end) + "\n({ messagesForConversation })";
  const { messagesForConversation } = runInNewContext(helpers, { Date });
  const original = [{ user: "alice", message: "private", created_at: "2026-01-01T00:00:00Z" }];
  const joins = [{ user: "mod-bot", message: "newuser just joined!", created_at: "2026-01-02T00:00:00Z" }];
  assert.equal(messagesForConversation("bob", original, joins), original);
  assert.equal(messagesForConversation("g:abc123", original, joins), original);
  const main = messagesForConversation("everyone", original, joins);
  assert.equal(main.length, 2);
  assert.equal(main[1].globalJoin, true);
});

test("mod-bot is excluded from private DM partners and notification polling", () => {
  assert.ok(html.includes('!sameUser(name, "mod-bot")'));
  assert.ok(html.includes('.filter(row => !sameUser(row.partner, "mod-bot"))'));
  assert.ok(!html.includes('const seenKey = "hbu-join-notifications:rocky"'));
});

test("microphone flow checks HTTPS and mediaDevices before enabling the mic", () => {
  assert.ok(html.includes("window.isSecureContext === false"));
  assert.ok(html.includes("navigator.mediaDevices.getUserMedia"));
  assert.ok(html.includes("Allow microphone access for HBU"));
  assert.ok(html.includes("No microphone was found."));
});

test("new-account signup trigger posts publicly and does not send a private mod-bot DM", () => {
  assert.ok(signupSql.includes("values ('mod-bot', 'everyone', new.username || ' just joined!')"));
  assert.ok(!signupSql.includes("owner_name"));
  assert.ok(!signupSql.includes("values ('mod-bot', owner_name"));
  assert.ok(signupSql.includes("delete from public.messages"));
});
