import { readFile } from "node:fs/promises";

const source = await readFile(new URL("../index.html", import.meta.url), "utf8");
const key = source.match(/const supabaseAnonKey\s*=\s*"([^"]+)"/)?.[1];
const project = source.match(/const supabaseProjectUrl\s*=\s*"([^"]+)"/)?.[1];
if (!key || !project) throw new Error("Could not read the public HBU service configuration.");

const gateway = `${project}/functions/v1/hbu-gateway`;
const probes = [
  {
    name: "Supabase auth health",
    url: `${project}/auth/v1/health`,
    expected: status => status === 200
  },
  {
    name: "gateway preflight",
    url: `${gateway}/rest/v1/rpc/hbu_leaderboard`,
    method: "OPTIONS",
    expected: status => status >= 200 && status < 300
  },
  ...["hbu_requests_get", "hbu_links_get", "hbu_leaderboard"].map(name => ({
    name,
    url: `${gateway}/rest/v1/rpc/${name}`,
    method: "POST",
    body: "{}",
    expected: status => status === 200
  })),
  {
    name: "public chat history",
    url: `${gateway}/rest/v1/messages?select=id,user,message,text_color,created_at&receiver=eq.everyone&order=created_at.desc&limit=1`,
    expected: status => status === 200
  },
  {
    name: "account service",
    url: `${project}/functions/v1/send-message`,
    method: "POST",
    body: JSON.stringify({ action: "login", username: `probe-${crypto.randomUUID().slice(0, 8)}`, password: "not-an-account" }),
    expected: status => status === 400 || status === 401
  }
];

const results = await Promise.all(probes.map(async ({ name, url, method = "GET", body, expected }) => {
  try {
    const response = await fetch(url, {
      method,
      headers: { apikey: key, "Content-Type": "application/json" },
      body,
      signal: AbortSignal.timeout(15000)
    });
    const responseBody = await response.json().catch(() => null);
    if (expected(response.status)) return { ok: true, text: `${name}: OK (HTTP ${response.status})` };
    const message = typeof responseBody?.message === "string" ? responseBody.message : typeof responseBody?.error === "string" ? responseBody.error : "Unexpected response";
    return { ok: false, text: `${name}: HTTP ${response.status} — ${message}` };
  } catch (error) {
    return { ok: false, text: `${name}: network request failed (${error.name})` };
  }
}));
for (const result of results) console.log(result.text);
if (results.some(result => !result.ok)) process.exitCode = 1;
