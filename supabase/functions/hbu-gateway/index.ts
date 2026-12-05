// HBU2 browser-facing gateway hosted on the Supabase project domain.
// This avoids requiring school networks to allow the separate workers.dev hostname.
// The private gateway token is injected server-side and is never sent to browsers.

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
// Same private token used by the Cloudflare gateway and the database lockdown.
// It is injected only by this server-side Edge Function, never by the browser.
const GATEWAY_TOKEN = Deno.env.get("HBU_GATEWAY_TOKEN") ?? "";
const GATEWAY_PREFIX = "/hbu-gateway";

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, PATCH, PUT, DELETE, HEAD, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-hbu-device-id, prefer, range, cache-control, pragma, x-requested-with",
  "Access-Control-Expose-Headers": "content-range, x-hbu-request-id",
  "Access-Control-Max-Age": "86400",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS_HEADERS, "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
  });
}

function getTargetPath(req: Request) {
  const url = new URL(req.url);
  const path = url.pathname;
  const markerIndex = path.indexOf(GATEWAY_PREFIX);

  // Supabase may expose the full incoming URL or a path rewritten by its
  // Edge Runtime. Extract only explicitly supported upstream route suffixes.
  if (markerIndex >= 0) {
    const suffix = path.slice(markerIndex + GATEWAY_PREFIX.length);
    if (suffix.startsWith("/rest/v1/") ||
        suffix === "/functions/v1/send-message") {
      return suffix + url.search;
    }
  }

  const restIndex = path.lastIndexOf("/rest/v1/");
  if (restIndex >= 0) return path.slice(restIndex) + url.search;

  const sendMessageSuffix = "/functions/v1/send-message";
  if (path.endsWith(sendMessageSuffix)) return sendMessageSuffix + url.search;
  if (path === "/send-message") return "/functions/v1/send-message" + url.search;
  if (path.startsWith("/rest/v1/")) return path + url.search;
  if (path === "/functions/v1/send-message") return path + url.search;

  return "";
}

function getRouteLimit(path: string, method: string, body: Uint8Array | null) {
  if (path.startsWith("/functions/v1/send-message") && body) {
    try {
      const action = JSON.parse(new TextDecoder().decode(body)).action;
      if (action === "login") return { name: "login", ip: 30, device: 5, window: 900 };
      if (action === "signup") return { name: "signup", ip: 5, device: 2, window: 3600 };
      if (action === "admin_role_policy_status" || action === "admin_role_policy_accept") {
        return { name: "role_policy", ip: 60, device: 30, window: 60 };
      }
    } catch {
      // The upstream function returns its normal malformed-body response.
    }
  }
  if (/^\/rest\/v1\/rpc\/hbu_(?:wallet|plates)$/.test(path)) return { name: "wallet_read", ip: 120, device: 60, window: 60 };
  // Profile reads share school networks but must not consume the write RPC budget.
  if (method === "POST" && /^\/rest\/v1\/rpc\/hbu_(?:social_profile|profile_followers)$/.test(path)) {
    return { name: "profile_read", ip: 600, device: 20, window: 60 };
  }
  // Typing indicators poll every two seconds and must not exhaust other RPCs.
  if (method === "POST" && path === "/rest/v1/rpc/hbu_typing_who") return { name: "typing_read", ip: 1200, device: 40, window: 60 };
  if (method === "POST" && path === "/rest/v1/rpc/hbu_typing_ping") return { name: "typing_ping", ip: 1200, device: 30, window: 60 };
  if (method === "POST" && path === "/rest/v1/rpc/hbu_clicker") return { name: "clicker", ip: 600, device: 20, window: 60 };
  if (/^\/rest\/v1\/rpc\/hbu_survival_sync$/.test(path)) return { name: "survival_sync", ip: 1200, device: 40, window: 60 };
  if (/^\/rest\/v1\/rpc\/hbu_(?:spin|gamble|buy_plate|equip_plate|transfer_coins)$/.test(path)) return { name: "economy_action", ip: 60, device: 20, window: 60 };
  if (/^\/rest\/v1\/rpc\/hbu_(?:inbox|dm_partners|get_dms)$/.test(path)) return { name: "dm_read", ip: 120, device: 60, window: 60 };
  if (/^\/rest\/v1\/rpc\/hbu_whats_new_(?:status|dismiss)$/.test(path)) return { name: "whats_new", ip: 120, device: 30, window: 60 };
  if (path.startsWith("/rest/v1/rpc/")) return { name: "rpc", ip: 120, device: 15, window: 60 };
  if (path.startsWith("/functions/v1/send-message")) return { name: "function", ip: 30, device: 15, window: 60 };
  if (path.startsWith("/rest/v1/")) return { name: "rest", ip: 60, device: 30, window: 60 };
  return { name: "default", ip: 30, device: 15, window: 60 };
}

async function checkLimit(subject: string, route: string, limit: number, windowSeconds: number) {
  const response = await fetch(`${SUPABASE_URL}/rest/v1/rpc/hbu_edge_rate_limit`, {
    method: "POST",
    headers: {
      apikey: SERVICE_KEY,
      Authorization: `Bearer ${SERVICE_KEY}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      p_subject: subject,
      p_action: route,
      p_limit: limit,
      p_window_seconds: windowSeconds,
    }),
  });
  if (!response.ok) {
    console.error("HBU2 gateway rate limiter failed:", response.status, await response.text().catch(() => ""));
    throw new Error("HBU2 security checks are temporarily unavailable.");
  }
  return await response.json() === true;
}

const BAD_AUTH_LIMIT = 30;
const BAD_AUTH_WINDOW = 300;

// Failed password attempts are counted per network; once over the limit,
// every request from it is refused until the window rolls over.
async function isBadAuthBlocked(subject: string) {
  const bucket = Math.floor(Date.now() / 1000 / BAD_AUTH_WINDOW) * BAD_AUTH_WINDOW;
  const url = `${SUPABASE_URL}/rest/v1/hbu_edge_rate_buckets?select=hits&subject=eq.${encodeURIComponent(subject)}&action=eq.bad_auth&window_start=eq.${bucket}&limit=1`;
  const response = await fetch(url, { headers: { apikey: SERVICE_KEY, Authorization: `Bearer ${SERVICE_KEY}` } });
  if (!response.ok) throw new Error("bad-auth lookup failed");
  const rows = await response.json();
  return Array.isArray(rows) && rows.length > 0 && Number(rows[0].hits) > BAD_AUTH_LIMIT;
}

async function hashedIp(req: Request) {
  const raw = (req.headers.get("cf-connecting-ip") ??
    req.headers.get("x-real-ip") ??
    req.headers.get("x-forwarded-for") ??
    "unknown").split(",")[0].trim().slice(0, 100);
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(raw));
  const hash = Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
  return `ip:${hash}`;
}

function isMessageHistoryRead(path: string, method: string, body: Uint8Array | null) {
  if ((method === "GET" && path.startsWith("/rest/v1/messages")) ||
      (method === "POST" && /^\/rest\/v1\/rpc\/hbu_(?:inbox|dm_partners|get_dms)(?:\?|$)/.test(path))) {
    return true;
  }

  // load_chat is a read-only action carried through send-message.
  // Exempt it from gateway usage buckets so refreshing/loading chat history
  // cannot exhaust the device request quota. Writes remain rate-limited.
  if (method === "POST" && path.startsWith("/functions/v1/send-message") && body) {
    try {
      return JSON.parse(new TextDecoder().decode(body)).action === "load_chat";
    } catch {
      return false;
    }
  }
  return false;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS_HEADERS });

  if (!SUPABASE_URL || !SERVICE_KEY) {
    return json({ error: "HBU2 gateway is not configured. Requests are blocked until setup is complete." }, 503);
  }

  let target = getTargetPath(req);

  // Supabase's Edge Runtime can expose only the function root path
  // (/hbu-gateway), even when the browser requested a nested suffix.
  // The browser-facing gateway uses POST at its root only for send-message
  // actions such as login and signup, so safely normalize that request.
  if (!target && req.method === "POST" && new URL(req.url).pathname === GATEWAY_PREFIX) {
    target = "/functions/v1/send-message";
  }

  const pathname = target.split("?")[0];
  const validTarget = pathname.startsWith("/rest/v1/") || pathname === "/functions/v1/send-message";
  if (!validTarget) return json({ error: "Gateway route not found.", receivedPath: new URL(req.url).pathname }, 404);
  if (!["GET", "POST", "PATCH", "PUT", "DELETE", "HEAD"].includes(req.method)) {
    return json({ error: "Method not allowed." }, 405);
  }
  if (!req.headers.get("apikey")) return json({ error: "Missing Supabase publishable API key." }, 401);
  // These three read-only DM RPCs authenticate the HBU username/password
  // inside their SQL functions. Execute them with the server-side role so
  // they do not depend on the separately rotated PostgREST gateway token.
  // Do not broaden this exception to arbitrary REST routes.
  const isDirectMessageReadRpc =
    req.method === "POST" &&
    new RegExp("^/rest/v1/rpc/hbu_(?:inbox|dm_partners|get_dms)$").test(pathname);

  // All other browser-facing REST calls require the private gateway token.
  if (pathname.startsWith("/rest/v1/") && !isDirectMessageReadRpc && GATEWAY_TOKEN.length < 40) {
    return json({ error: "HBU2 gateway token is not configured in Supabase Edge Function secrets." }, 503);
  }

  let body: Uint8Array | null = null;
  if (req.method !== "GET" && req.method !== "HEAD") {
    const bytes = new Uint8Array(await req.arrayBuffer());
    if (bytes.byteLength > 256 * 1024) return json({ error: "Request body is too large." }, 413);
    body = bytes;
  }

  const clientIp = await hashedIp(req);
  try {
    if (await isBadAuthBlocked(clientIp)) {
      return json({ error: "Too many failed login attempts. Please wait a few minutes." }, 429);
    }
  } catch (error) {
    console.error("HBU2 bad-auth check failed:", error);
  }

  if (!isMessageHistoryRead(target, req.method, body)) {
    try {
      const ip = clientIp;
      const route = getRouteLimit(pathname, req.method, body);
      const ipAllowed = await checkLimit(ip, route.name, route.ip, route.window);
      if (!ipAllowed) return json({ error: "Network request limit reached. Please wait." }, 429);

      const device = req.headers.get("x-hbu-device-id") ?? "";
      if (/^[a-f0-9-]{36}$/i.test(device)) {
        const deviceAllowed = await checkLimit(`device:${device.toLowerCase()}`, route.name, route.device, route.window);
        if (!deviceAllowed) return json({ error: "Device request limit reached. Please wait." }, 429);
      }
    } catch (error) {
      console.error("HBU2 gateway rate limiter failed closed:", error);
      return json({ error: "HBU2 security checks are temporarily unavailable. Please retry shortly." }, 503);
    }
  }

  const upstreamUrl = new URL(target, SUPABASE_URL);
  const headers = new Headers();
  for (const name of ["authorization", "apikey", "content-type", "prefer", "range", "accept", "x-client-info", "cache-control", "pragma"]) {
    const value = req.headers.get(name);
    if (value) headers.set(name, value);
  }
  if (pathname.startsWith("/rest/v1/") && !isDirectMessageReadRpc) {
    headers.set("x-hbu-gateway-token", GATEWAY_TOKEN);
  }
  if (isDirectMessageReadRpc) {
    // The SQL RPCs verify p_username and p_password before returning any DM
    // data. The service-role JWT also satisfies the database pre-request
    // gateway hook, avoiding a stale gateway-token hash for these reads.
    headers.set("apikey", SERVICE_KEY);
    headers.set("Authorization", "Bearer " + SERVICE_KEY);
  }
  if (pathname === "/functions/v1/send-message") {
    // The upstream request uses service-role auth. Keep apikey and
    // Authorization on the same key; mixing the browser publishable key
    // with the service-role bearer token causes Supabase's
    // "Conflicting API keys" rejection.
    headers.set("apikey", SERVICE_KEY);
    headers.set("Authorization", "Bearer " + SERVICE_KEY);
  }

  if (pathname === "/rest/v1/messages" && req.method === "GET") {
    // Expose only the public chat feed and its non-sensitive display columns.
    const requested = new URL(upstreamUrl);
    const select = requested.searchParams.get("select");
    const receiver = requested.searchParams.get("receiver");
    const limit = Number(requested.searchParams.get("limit") || "100");
    if (receiver !== "eq.everyone" || select !== "id,user,message,text_color,created_at" || !Number.isInteger(limit) || limit < 1 || limit > 100) {
      return json({ error: "Only the public chat history query is allowed." }, 403);
    }
    // This proxy path also uses service-role auth, so both API-key
    // headers must identify the same key.
    headers.set("apikey", SERVICE_KEY);
    headers.set("Authorization", "Bearer " + SERVICE_KEY);
  }

  try {
    const upstream = await fetch(upstreamUrl, {
      method: req.method,
      headers,
      body: body && req.method !== "GET" && req.method !== "HEAD" ? body : undefined,
      redirect: "manual",
    });
    if (upstream.status >= 400 && upstream.status < 500 && req.method === "POST") {
      const text = await upstream.clone().text().catch(() => "");
      if (/Wrong username or password/i.test(text)) {
        await checkLimit(clientIp, "bad_auth", BAD_AUTH_LIMIT, BAD_AUTH_WINDOW).catch(() => true);
      }
    }
    const responseHeaders = new Headers(upstream.headers);
    for (const [name, value] of Object.entries(CORS_HEADERS)) responseHeaders.set(name, value);
    responseHeaders.set("Cache-Control", "no-store");
    responseHeaders.set("X-HBU-Gateway", "active");
    return new Response(upstream.body, {
      status: upstream.status,
      statusText: upstream.statusText,
      headers: responseHeaders,
    });
  } catch (error) {
    console.error("HBU2 gateway upstream request failed:", error);
    return json({ error: "The HBU2 service is temporarily unavailable." }, 502);
  }
});
