// Send Invite — self-serve account deletion.
//
// POST /functions/v1/delete-account   body: {"confirm":"DELETE"}
// Authorization: Bearer <user access token>
//
// Deploy with verify_jwt ON (the default — the OPPOSITE of the invite
// preview function):
//   supabase functions deploy delete-account
// (or Dashboard → Edge Functions → delete-account → deploy, and leave
// "Verify JWT" ON.) The platform check is only the first gate; this code
// also validates the token itself via auth.getUser() equivalent
// (GET /auth/v1/user) before doing anything.
//
// Security model:
// - The ONLY account ever deleted is the authenticated caller's. A user
//   id in the request body is ignored entirely — identity comes solely
//   from the verified JWT.
// - SUPABASE_SERVICE_ROLE_KEY is read from the Edge runtime environment
//   (auto-injected by Supabase). It is never in this repo or the frontend.
// - CORS is restricted to the production site (and localhost:8000 dev).
// - Errors are generic; internals are logged server-side only.
// - Rate limiting: deletion requires a valid session + explicit confirm,
//   and a deleted account cannot repeat the call. If abuse ever appears,
//   add a per-user attempt counter table or Supabase rate limits — the
//   blast radius today is limited to the caller's own account.

const ALLOWED_ORIGINS = new Set([
  "https://send-invite.github.io",
  "http://localhost:8000",
]);
const PHOTO_BUCKET = "invite-photos";
const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function corsHeaders(origin) {
  if (!origin || !ALLOWED_ORIGINS.has(origin)) return {};
  return {
    "access-control-allow-origin": origin,
    "access-control-allow-methods": "POST, OPTIONS",
    "access-control-allow-headers":
      "authorization, apikey, content-type, x-client-info",
    "access-control-max-age": "86400",
    vary: "Origin",
  };
}

function json(status, body, origin) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "content-type": "application/json",
      "cache-control": "no-store",
      ...corsHeaders(origin),
    },
  });
}

// deps is injectable for tests: {env(name), fetchFn(url, init)}.
export async function handle(req, deps) {
  const env = deps?.env ?? ((k) => Deno.env.get(k));
  const fetchFn = deps?.fetchFn ?? fetch;
  const origin = req.headers.get("origin") || "";

  if (origin && !ALLOWED_ORIGINS.has(origin)) {
    return json(403, { error: "forbidden" }, "");
  }
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: corsHeaders(origin) });
  }
  if (req.method !== "POST") {
    return json(405, { error: "method_not_allowed" }, origin);
  }

  const supabaseUrl = (env("SUPABASE_URL") || "").replace(/\/$/, "");
  const anonKey = env("SUPABASE_ANON_KEY") || "";
  const serviceKey = env("SUPABASE_SERVICE_ROLE_KEY") || "";
  if (!supabaseUrl || !anonKey || !serviceKey) {
    console.error("delete-account: missing Supabase env");
    return json(500, { error: "server_error" }, origin);
  }

  const auth = req.headers.get("authorization") || "";
  const token = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
  if (!token) return json(401, { error: "unauthorized" }, origin);

  // Identify the caller from their JWT — never from the request body.
  let uid = "";
  try {
    const r = await fetchFn(supabaseUrl + "/auth/v1/user", {
      headers: { apikey: anonKey, authorization: "Bearer " + token },
    });
    if (!r.ok) return json(401, { error: "unauthorized" }, origin);
    const user = await r.json();
    uid = typeof user?.id === "string" ? user.id : "";
  } catch (e) {
    console.error("delete-account: getUser failed", e);
    return json(401, { error: "unauthorized" }, origin);
  }
  if (!UUID_RE.test(uid)) return json(401, { error: "unauthorized" }, origin);

  let body = null;
  try {
    body = await req.json();
  } catch (_) { /* handled below */ }
  if (!body || body.confirm !== "DELETE") {
    return json(400, { error: "confirmation_required" }, origin);
  }

  const adminHeaders = {
    apikey: serviceKey,
    authorization: "Bearer " + serviceKey,
    "content-type": "application/json",
  };

  // Best-effort photo cleanup first. If it fails we still delete the
  // account: an orphaned photo is less bad than an undeletable account,
  // and the response reports the partial cleanup honestly.
  let photosRemoved = true;
  try {
    const paths = [];
    for (let offset = 0; ; offset += 100) {
      const r = await fetchFn(
        supabaseUrl + "/storage/v1/object/list/" + PHOTO_BUCKET,
        {
          method: "POST",
          headers: adminHeaders,
          body: JSON.stringify({ prefix: uid, limit: 100, offset }),
        },
      );
      if (!r.ok) throw new Error("list " + r.status);
      const items = await r.json();
      if (!Array.isArray(items) || items.length === 0) break;
      for (const it of items) {
        // Skip folder placeholders (id === null); only delete files
        // directly under the caller's own folder.
        if (it && it.id && typeof it.name === "string" &&
            !it.name.includes("/")) {
          paths.push(uid + "/" + it.name);
        }
      }
      if (items.length < 100) break;
    }
    for (let i = 0; i < paths.length; i += 100) {
      const r = await fetchFn(
        supabaseUrl + "/storage/v1/object/" + PHOTO_BUCKET,
        {
          method: "DELETE",
          headers: adminHeaders,
          body: JSON.stringify({ prefixes: paths.slice(i, i + 100) }),
        },
      );
      if (!r.ok) throw new Error("remove " + r.status);
    }
  } catch (e) {
    console.error("delete-account: photo cleanup failed", e);
    photosRemoved = false;
  }

  // Delete the auth user; FK cascades remove profile/events/guests/rsvps.
  try {
    const r = await fetchFn(
      supabaseUrl + "/auth/v1/admin/users/" + encodeURIComponent(uid),
      { method: "DELETE", headers: adminHeaders },
    );
    if (!r.ok) {
      console.error("delete-account: admin delete failed", r.status);
      return json(500, { error: "server_error" }, origin);
    }
  } catch (e) {
    console.error("delete-account: admin delete error", e);
    return json(500, { error: "server_error" }, origin);
  }

  return json(200, { deleted: true, photos_removed: photosRemoved }, origin);
}

if (import.meta.main) {
  Deno.serve((req) => handle(req));
}
