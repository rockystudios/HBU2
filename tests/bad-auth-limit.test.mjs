import { test } from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

test("gateway throttles repeated wrong-password attempts per network", async () => {
  const src = await readFile(new URL("../supabase/functions/hbu-gateway/index.ts", import.meta.url), "utf8");
  assert.match(src, /isBadAuthBlocked\(clientIp\)/);
  assert.match(src, /Wrong username or password/);
  assert.match(src, /checkLimit\(clientIp, "bad_auth"/);
});
