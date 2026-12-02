import { readFile } from "node:fs/promises";

const source = await readFile(new URL("../index.html", import.meta.url), "utf8");
const key = source.match(/const supabaseAnonKey\s*=\s*"([^"]+)"/)?.[1];
const project = source.match(/const supabaseProjectUrl\s*=\s*"([^"]+)"/)?.[1];
if (!key || !project) throw new Error("Could not read the public HBU service configuration.");

let failed = false;
for (const name of ["hbu_requests_get", "hbu_links_get", "hbu_leaderboard"]) {
  try {
    const response = await fetch(`${project}/functions/v1/hbu-gateway/rest/v1/rpc/${name}`, {
      method: "POST",
      headers: { apikey: key, "Content-Type": "application/json" },
      body: "{}",
      signal: AbortSignal.timeout(15000)
    });
    const body = await response.json().catch(() => null);
    if (response.ok) {
      console.log(`${name}: OK (HTTP ${response.status})`);
    } else {
      failed = true;
      const message = typeof body?.message === "string" ? body.message : typeof body?.error === "string" ? body.error : "Unexpected response";
      console.log(`${name}: HTTP ${response.status} — ${message}`);
    }
  } catch (error) {
    failed = true;
    console.log(`${name}: network request failed (${error.name})`);
  }
}
if (failed) process.exitCode = 1;
