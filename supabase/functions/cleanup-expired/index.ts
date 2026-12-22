// Send Invite — automatic cleanup of old invitations.
//
// POST /functions/v1/cleanup-expired
// Authorization: Bearer <service_role key>   (sent by pg_cron + pg_net,
// read from Supabase Vault — see migrations/2026-12-21-auto-cleanup.sql)
//
// Deploy with verify_jwt ON (the default, like delete-account):
//   supabase functions deploy cleanup-expired
//
// What it deletes (daily, batch of at most 500, oldest first):
//   * every event — draft, published or cancelled — whose event_date is
//     more than 60 days in the past (event_date < today UTC - 60 days);
//   * drafts with no event_date untouched for 90+ days (defensive: the
//     app and schema require a date, but legacy rows may not have one).
// Guests and RSVPs go with the event via ON DELETE CASCADE. Uploaded
// photos are removed FIRST through the Storage API — deleting rows from
// storage.objects in SQL would orphan the underlying S3 bytes and keep
// counting against storage quota, so that route is never used.
//
// Safety:
//   * Caller must present the exact service_role key (platform verify_jwt
//     also checks the signature). Anon/user tokens get 401, so nobody can
//     trigger this from the public site.
//   * Criteria are fixed in code; the request body is ignored, so even a
//     valid call can only delete already-expired events. Idempotent:
//     re-running deletes nothing new.
//   * If photo removal fails, the run aborts WITHOUT deleting event rows
//     and retries tomorrow — no half-deleted invites.
//   * Response/log contain counts only, never guest data.

const PHOTO_BUCKET = "invite-photos";
const BATCH_LIMIT = 500;
const RETENTION_DAYS = 60;
const STALE_DRAFT_DAYS = 90;
const PHOTO_PATH_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[a-z0-9][a-z0-9-]{2,79}\.jpg$/i;

function json(status, body) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });
}

// Storage path (<owner_id>/<slug>.jpg) from a stored public photo URL,
// or null for data-URL fallbacks / design photos / anything unexpected.
export function photoPathOf(photoUrl) {
  if (typeof photoUrl !== "string") return null;
  const marker = "/object/public/" + PHOTO_BUCKET + "/";
  const i = photoUrl.indexOf(marker);
  if (i < 0) return null;
  let path = photoUrl.slice(i + marker.length).split(/[?#]/)[0];
  try {
    path = decodeURIComponent(path);
  } catch (_) { /* keep raw; regex below rejects junk */ }
  return PHOTO_PATH_RE.test(path) ? path : null;
}

// Both orientation variants (<slug>.jpg and <slug>-p.jpg), so replacing
// a photo in the other orientation never leaves an orphan behind.
export function photoPathsOf(photoUrl) {
  const path = photoPathOf(photoUrl);
  if (!path) return [];
  const base = path.replace(/-p\.jpg$/i, "").replace(/\.jpg$/i, "");
  return [base + ".jpg", base + "-p.jpg"];
}

export function cutoffDate(now, days) {
  const d = new Date(now);
  d.setUTCDate(d.getUTCDate() - days);
  return d.toISOString().slice(0, 10);
}

// deps is injectable for tests: {env(name), fetchFn(url, init), now()}.
export async function handle(req, deps) {
  const env = deps?.env ?? ((k) => Deno.env.get(k));
  const fetchFn = deps?.fetchFn ?? fetch;
  const now = deps?.now ? deps.now() : new Date();

  if (req.method !== "POST") return json(405, { error: "method_not_allowed" });

  const supabaseUrl = (env("SUPABASE_URL") || "").replace(/\/$/, "");
  const serviceKey = env("SUPABASE_SERVICE_ROLE_KEY") || "";
  if (!supabaseUrl || !serviceKey) {
    console.error("cleanup-expired: missing Supabase env");
    return json(500, { error: "server_error" });
  }

  const auth = req.headers.get("authorization") || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  if (!token || token !== serviceKey) return json(401, { error: "unauthorized" });

  const headers = {
    apikey: serviceKey,
    authorization: "Bearer " + serviceKey,
    "content-type": "application/json",
  };

  const cutoff = cutoffDate(now, RETENTION_DAYS);
  const staleBefore = new Date(
    now.getTime() - STALE_DRAFT_DAYS * 86400000,
  ).toISOString();
  const query = new URLSearchParams({
    select: "id,photo_url",
    or: `(event_date.lt.${cutoff},and(event_date.is.null,status.eq.draft,updated_at.lt.${staleBefore}))`,
    order: "event_date.asc.nullsfirst",
    limit: String(BATCH_LIMIT),
  });

  let events;
  try {
    const r = await fetchFn(supabaseUrl + "/rest/v1/events?" + query, { headers });
    if (!r.ok) throw new Error("select " + r.status);
    events = await r.json();
    if (!Array.isArray(events)) throw new Error("select: bad payload");
  } catch (e) {
    console.error("cleanup-expired: select failed", e);
    return json(502, { error: "cleanup_failed" });
  }

  if (events.length === 0) {
    console.log("cleanup-expired: nothing expired (cutoff " + cutoff + ")");
    return json(200, { deleted_events: 0, deleted_photos: 0, cutoff });
  }

  // Photos first, via the Storage API (real S3 deletion). Abort the run
  // on failure so rows and photos never disagree; tomorrow retries.
  const photoPaths = [...new Set(
    events.flatMap((ev) => photoPathsOf(ev.photo_url)),
  )];
  // deleted_photos counts events whose photo was removed (both
  // orientation variants are attempted per event).
  const photoCount = events.filter((ev) => photoPathOf(ev.photo_url)).length;
  try {
    for (let i = 0; i < photoPaths.length; i += 100) {
      const r = await fetchFn(
        supabaseUrl + "/storage/v1/object/" + PHOTO_BUCKET,
        {
          method: "DELETE",
          headers,
          body: JSON.stringify({ prefixes: photoPaths.slice(i, i + 100) }),
        },
      );
      if (!r.ok) throw new Error("photo remove " + r.status);
    }
  } catch (e) {
    console.error("cleanup-expired: photo removal failed, aborting", e);
    return json(502, { error: "cleanup_failed" });
  }

  // Delete the events; guests/RSVPs cascade. Re-check the expiry
  // criteria in the DELETE itself so a row edited back to a future date
  // between select and delete is never removed.
  const ids = events.map((ev) => ev.id).filter((id) =>
    /^[0-9a-f-]{36}$/i.test(id || "")
  );
  let deleted = 0;
  try {
    const delQuery = new URLSearchParams({
      id: `in.(${ids.join(",")})`,
      or: `(event_date.lt.${cutoff},and(event_date.is.null,status.eq.draft,updated_at.lt.${staleBefore}))`,
    });
    const r = await fetchFn(supabaseUrl + "/rest/v1/events?" + delQuery, {
      method: "DELETE",
      headers: { ...headers, prefer: "return=representation" },
    });
    if (!r.ok) throw new Error("delete " + r.status);
    const rows = await r.json().catch(() => []);
    deleted = Array.isArray(rows) ? rows.length : 0;
  } catch (e) {
    console.error("cleanup-expired: event delete failed", e);
    return json(502, { error: "cleanup_failed" });
  }

  console.log(
    `cleanup-expired: deleted ${deleted} events, ${photoCount} photos (cutoff ${cutoff})`,
  );
  return json(200, {
    deleted_events: deleted,
    deleted_photos: photoCount,
    cutoff,
  });
}

if (import.meta.main) {
  Deno.serve((req) => handle(req));
}
