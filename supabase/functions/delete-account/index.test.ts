// Tests for the delete-account function.
// Run: deno test supabase/functions/delete-account/index.test.ts
// (All Supabase calls are mocked via injected deps; no env vars needed.)

import { handle } from "./index.ts";

function assert(cond, msg) {
  if (!cond) throw new Error("assert failed: " + msg);
}

const UID = "a42da3f0-b9f7-4a17-b74c-f97c9a341114";
const OTHER = "11111111-2222-3333-4444-555555555555";
const ENV = {
  SUPABASE_URL: "https://example.supabase.co",
  SUPABASE_ANON_KEY: "anon-test",
  SUPABASE_SERVICE_ROLE_KEY: "service-test",
};

function mockFetch(calls, opts = {}) {
  return (url, init = {}) => {
    calls.push({ url, method: init.method || "GET", body: init.body });
    const json = (status, data) =>
      Promise.resolve(new Response(JSON.stringify(data), { status }));
    if (url.endsWith("/auth/v1/user")) {
      return opts.badToken
        ? json(401, { msg: "invalid" })
        : json(200, { id: UID, email: "host@example.com" });
    }
    if (url.includes("/storage/v1/object/list/")) {
      return opts.storageFails
        ? json(500, {})
        : json(200, [{ id: "1", name: "party.jpg" }, { id: null, name: "sub" }]);
    }
    if (url.includes("/storage/v1/object/invite-photos")) return json(200, []);
    if (url.includes("/auth/v1/admin/users/")) {
      return opts.deleteFails ? json(500, {}) : json(200, {});
    }
    return json(404, {});
  };
}

function deps(calls, opts) {
  return { env: (k) => ENV[k], fetchFn: mockFetch(calls, opts) };
}

function req({ method = "POST", origin = "https://send-invite.github.io",
               token = "good-token", body = { confirm: "DELETE" } } = {}) {
  const headers = { "content-type": "application/json" };
  if (origin) headers.origin = origin;
  if (token) headers.authorization = "Bearer " + token;
  return new Request("https://example.supabase.co/functions/v1/delete-account", {
    method,
    headers,
    body: method === "POST" ? JSON.stringify(body) : undefined,
  });
}

Deno.test("happy path deletes only the caller, photos first", async () => {
  const calls = [];
  // Body tries to inject another user's id — must be ignored.
  const r = await handle(req({ body: { confirm: "DELETE", user_id: OTHER, id: OTHER } }), deps(calls));
  assert(r.status === 200, "200, got " + r.status);
  const data = await r.json();
  assert(data.deleted === true && data.photos_removed === true, "flags");
  const del = calls.find((c) => c.url.includes("/auth/v1/admin/users/"));
  assert(del && del.url.endsWith("/" + UID), "deletes caller uid only");
  assert(!calls.some((c) => c.url.includes(OTHER)), "other id never used");
  const remove = calls.find((c) => c.method === "DELETE" && c.url.includes("/storage/"));
  assert(remove && remove.body.includes(UID + "/party.jpg"), "own photo removed");
  assert(r.headers.get("access-control-allow-origin") ===
    "https://send-invite.github.io", "CORS origin echoed");
});

Deno.test("no token / bad token -> 401, nothing deleted", async () => {
  for (const opts of [{ token: "" }, { token: "bad" }]) {
    const calls = [];
    const r = await handle(req(opts), deps(calls, { badToken: !!opts.token }));
    assert(r.status === 401, "401, got " + r.status);
    assert(!calls.some((c) => c.url.includes("/admin/")), "no admin call");
  }
});

Deno.test("missing/wrong confirm -> 400, nothing deleted", async () => {
  for (const body of [{}, { confirm: "delete" }, { confirm: "yes" }]) {
    const calls = [];
    const r = await handle(req({ body }), deps(calls));
    assert(r.status === 400, "400, got " + r.status);
    assert(!calls.some((c) => c.url.includes("/admin/")), "no admin call");
  }
});

Deno.test("wrong method -> 405; OPTIONS preflight -> 204 with CORS", async () => {
  const r1 = await handle(req({ method: "GET" }), deps([]));
  assert(r1.status === 405, "405, got " + r1.status);
  const r2 = await handle(req({ method: "OPTIONS" }), deps([]));
  assert(r2.status === 204, "204, got " + r2.status);
  assert(r2.headers.get("access-control-allow-methods").includes("POST"),
    "preflight methods");
});

Deno.test("foreign origin -> 403, no CORS header", async () => {
  const calls = [];
  const r = await handle(req({ origin: "https://evil.example" }), deps(calls));
  assert(r.status === 403, "403, got " + r.status);
  assert(!r.headers.get("access-control-allow-origin"), "no ACAO");
  assert(calls.length === 0, "no upstream calls");
});

Deno.test("storage failure still deletes account, reports partial", async () => {
  const calls = [];
  const r = await handle(req(), deps(calls, { storageFails: true }));
  assert(r.status === 200, "200, got " + r.status);
  const data = await r.json();
  assert(data.deleted === true && data.photos_removed === false, "partial flag");
});

Deno.test("admin delete failure -> generic 500, no internals", async () => {
  const r = await handle(req(), deps([], { deleteFails: true }));
  assert(r.status === 500, "500, got " + r.status);
  const text = await r.text();
  assert(text === JSON.stringify({ error: "server_error" }), "generic body");
});
