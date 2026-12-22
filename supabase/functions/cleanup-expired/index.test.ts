// Tests for the cleanup-expired function.
// Run: deno test supabase/functions/cleanup-expired/index.test.ts
// (All Supabase calls are mocked via injected deps; no env vars needed.)

import { cutoffDate, handle, photoPathOf, photoPathsOf } from "./index.ts";

function assert(cond, msg) {
  if (!cond) throw new Error("assert failed: " + msg);
}

const ENV = {
  SUPABASE_URL: "https://example.supabase.co",
  SUPABASE_SERVICE_ROLE_KEY: "service-test",
};
const NOW = new Date("2026-12-21T03:17:00Z");
const UID = "a42da3f0-b9f7-4a17-b74c-f97c9a341114";
const EV1 = "11111111-2222-3333-4444-555555555555";
const EV2 = "22222222-3333-4444-5555-666666666666";
const PHOTO =
  `https://example.supabase.co/storage/v1/object/public/invite-photos/${UID}/old-party-abc123.jpg`;

function mockFetch(calls, opts = {}) {
  return (url, init = {}) => {
    calls.push({ url, method: init.method || "GET", body: init.body });
    const json = (status, data) =>
      Promise.resolve(new Response(JSON.stringify(data), { status }));
    if (url.includes("/rest/v1/events") && (init.method || "GET") === "GET") {
      if (opts.selectFails) return json(500, {});
      return json(200, opts.events ?? [
        { id: EV1, photo_url: PHOTO },
        { id: EV2, photo_url: "data:image/jpeg;base64,AAAA" },
      ]);
    }
    if (url.includes("/storage/v1/object/invite-photos")) {
      return opts.photoFails ? json(500, {}) : json(200, []);
    }
    if (url.includes("/rest/v1/events") && init.method === "DELETE") {
      return opts.deleteFails
        ? json(500, {})
        : json(200, [{ id: EV1 }, { id: EV2 }]);
    }
    return json(404, {});
  };
}

function deps(calls, opts) {
  return {
    env: (k) => ENV[k],
    fetchFn: mockFetch(calls, opts),
    now: () => NOW,
  };
}

function req(token = "service-test", method = "POST") {
  const headers = { "content-type": "application/json" };
  if (token) headers.authorization = "Bearer " + token;
  return new Request("https://example.supabase.co/functions/v1/cleanup-expired", {
    method,
    headers,
    body: method === "POST" ? "{}" : undefined,
  });
}

Deno.test("cutoff is 60 days before today (UTC)", () => {
  assert(cutoffDate(NOW, 60) === "2026-10-22", cutoffDate(NOW, 60));
});

Deno.test("photoPathOf accepts only own-bucket slug photos", () => {
  assert(photoPathOf(PHOTO) === `${UID}/old-party-abc123.jpg`, "valid");
  assert(photoPathOf("data:image/jpeg;base64,AAAA") === null, "data url");
  assert(
    photoPathOf(
      "https://example.supabase.co/storage/v1/object/public/design-photos/tpl1.jpg",
    ) === null,
    "design photo",
  );
  assert(photoPathOf(PHOTO + "?v=2") === `${UID}/old-party-abc123.jpg`, "query");
  assert(photoPathOf(null) === null, "null");
  assert(
    photoPathOf(
      `https://example.supabase.co/storage/v1/object/public/invite-photos/${UID}/../secret.jpg`,
    ) === null,
    "traversal",
  );
});

Deno.test("rejects anon/user tokens and non-POST", async () => {
  const calls = [];
  assert((await handle(req("anon-key"), deps(calls))).status === 401, "anon");
  assert((await handle(req(""), deps(calls))).status === 401, "no token");
  assert(
    (await handle(req("service-test", "GET"), deps(calls))).status === 405,
    "GET",
  );
  assert(calls.length === 0, "no Supabase calls made");
});

Deno.test("deletes expired events and their photos, counts only", async () => {
  const calls = [];
  const res = await handle(req(), deps(calls));
  assert(res.status === 200, "status");
  const body = await res.json();
  assert(body.deleted_events === 2, "events " + JSON.stringify(body));
  assert(body.deleted_photos === 1, "photos");
  assert(body.cutoff === "2026-10-22", "cutoff");

  const select = calls.find((c) => c.method === "GET");
  const q = decodeURIComponent(select.url);
  assert(q.includes("event_date.lt.2026-10-22"), "expiry filter: " + q);
  assert(q.includes("event_date.is.null"), "stale draft filter");
  assert(q.includes("limit=500"), "batch limit");

  const photoDel = calls.find((c) => c.url.includes("/storage/v1/object/"));
  assert(photoDel.method === "DELETE", "photo delete method");
  const prefixes = JSON.parse(photoDel.body).prefixes;
  assert(
    prefixes.includes(`${UID}/old-party-abc123.jpg`) &&
      prefixes.includes(`${UID}/old-party-abc123-p.jpg`),
    "both orientation variants removed: " + prefixes,
  );

  const evDel = calls.find(
    (c) => c.url.includes("/rest/v1/events") && c.method === "DELETE",
  );
  const dq = decodeURIComponent(evDel.url);
  assert(dq.includes(EV1) && dq.includes(EV2), "ids in delete");
  assert(dq.includes("event_date.lt.2026-10-22"), "delete re-checks expiry");
  // Photos removed before rows.
  assert(calls.indexOf(photoDel) < calls.indexOf(evDel), "order");
});

Deno.test("nothing expired is a clean no-op", async () => {
  const calls = [];
  const res = await handle(req(), deps(calls, { events: [] }));
  assert(res.status === 200, "status");
  assert((await res.json()).deleted_events === 0, "zero");
  assert(calls.length === 1, "only the select ran");
});

Deno.test("photo failure aborts before deleting rows", async () => {
  const calls = [];
  const res = await handle(req(), deps(calls, { photoFails: true }));
  assert(res.status === 502, "status");
  assert(
    !calls.some((c) => c.url.includes("/rest/v1/events") && c.method === "DELETE"),
    "event rows untouched",
  );
});

Deno.test("select failure deletes nothing", async () => {
  const calls = [];
  const res = await handle(req(), deps(calls, { selectFails: true }));
  assert(res.status === 502, "status");
  assert(calls.length === 1, "only the failed select");
});

Deno.test("photoPathsOf returns both orientation variants", () => {
  const land = photoPathsOf(PHOTO);
  assert(land.length === 2 && land[1].endsWith("-p.jpg"), "landscape -> both");
  const port = photoPathsOf(PHOTO.replace(".jpg", "-p.jpg"));
  assert(
    port.includes(`${UID}/old-party-abc123.jpg`) &&
      port.includes(`${UID}/old-party-abc123-p.jpg`),
    "portrait -> both",
  );
  assert(photoPathsOf("data:image/jpeg;base64,AAAA").length === 0, "data url");
});
