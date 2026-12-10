import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { Script } from "node:vm";

const html = readFileSync(new URL("../index.html", import.meta.url), "utf8");
const sql = readFileSync(new URL("../supabase/app-store-ratings.sql", import.meta.url), "utf8");

test("all inline JavaScript in index.html parses", () => {
  const scriptPattern = /<script\\b([^>]*)>([\\s\\S]*?)<\\/script\\s*>/gi;
  const blocks = [...html.matchAll(scriptPattern)].filter(([, attributes, body]) => {
    if (!body.trim() || /\\bsrc\\s*=/.test(attributes)) return false;
    const type = attributes.match(/\\btype\\s*=\\s*["']?([^\\s"'>]+)/i)?.[1];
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

test("App Store uses an app-name list with a separate details page", () => {
  for (const id of [
    "store-list-view",
    "store-detail-view",
    "store-detail-back",
    "store-detail-name",
    "store-detail-description",
    "store-detail-actions",
    "store-detail-rating",
    "store-rating-actions",
    "pub-description"
  ]) {
    assert.ok(html.includes('id="' + id + '"'), "missing #" + id);
  }
  assert.ok(html.includes('name.className = "store-app-name"'));
  assert.ok(html.includes('name.addEventListener("click", () => openPlayerStoreDetail(row))'));
  assert.ok(html.includes('name.addEventListener("click", () => openOfficialStoreDetail(id))'));
  assert.ok(html.includes('rpc("hbu_app_store_details"'));
  assert.ok(html.includes('rpc("hbu_app_rate"'));
  assert.ok(html.includes('rpc("hbu_app_rating_state"'));
  assert.ok(!html.includes('card.className = "store-card"'), "the old store card grid should be gone");
});

test("App Store SQL stores optional descriptions and one Good/Bad vote per account", () => {
  assert.ok(sql.includes("add column if not exists description text not null default ''"));
  assert.ok(sql.includes("create table if not exists public.app_ratings"));
  assert.ok(sql.includes("primary key (username, app_id)"));
  assert.ok(sql.includes("hbu_app_publish_with_description"));
  assert.ok(sql.includes("hbu_app_store_details"));
  assert.ok(sql.includes("hbu_app_rating_state"));
  assert.ok(sql.includes("hbu_app_rate"));
  assert.ok(sql.includes("You cannot rate your own app."));
});
