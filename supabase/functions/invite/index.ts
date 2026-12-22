// Send Invite — shared-link preview endpoint.
//
// GET /functions/v1/invite?e=<slug>
//
// Chat/social crawlers (WhatsApp, Facebook, iMessage, X) don't run JS, so
// the static GitHub Pages invite page can't give them per-event Open Graph
// tags. This function returns a tiny HTML page with og:title /
// og:description / og:image (the event photo) for the published event to
// crawlers, HTTP-302-redirects regular browsers straight to the real
// invite page (Supabase serves function HTML as text/plain on
// *.supabase.co, so humans must not be left staring at markup), and
// serves the OG page with a meta-refresh redirect to unknown agents so
// previews still work for anything we don't recognise.
//
// Deploy with verify_jwt OFF: guests and crawlers are unauthenticated.
//   supabase functions deploy invite --no-verify-jwt
// (or Dashboard → Edge Functions → invite → turn "Verify JWT" off).
//
// Privacy: the preview contains only what the host published — title,
// host, date, venue/city, photo. Never guest names, counts, emails, or
// the full street address. Drafts/unknown slugs get the generic preview.

const SITE = "https://send-invite.github.io";
const DEFAULT_IMAGE = SITE + "/og-default.png";
// Design stock photos in our own public bucket, used as the preview image
// when the host has not uploaded their own photo. File per template id
// (tpl1.jpg … tpl33.jpg); keep in sync with design-photos/manifest.json.
const DESIGN_PHOTO_BASE =
  "https://nlqqukqwdgshzxorsrfh.supabase.co/storage/v1/object/public/design-photos/";
export function designPhotoUrl(templateId) {
  return /^tpl([1-9]|[12][0-9]|3[0-3])$/.test(templateId || "")
    ? DESIGN_PHOTO_BASE + templateId + ".jpg"
    : DEFAULT_IMAGE;
}
const GENERIC = {
  title: "Send Invite — Celebrate Every Moment. Invite Everyone.",
  description:
    "Create beautiful invitations, share them anywhere, and collect RSVPs free.",
  image: DEFAULT_IMAGE,
  url: SITE + "/",
};

export function esc(v) {
  return String(v ?? "").replace(/[&<>"']/g, (c) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    '"': "&quot;",
    "'": "&#39;",
  }[c]));
}

export function cityOf(address) {
  const parts = String(address || "").split(",").map((x) => x.trim())
    .filter(Boolean);
  if (parts.length >= 3) return parts[parts.length - 2];
  if (parts.length === 2) {
    return parts[1].replace(/\s+[A-Z]{2}(\s+\d{5}(-\d{4})?)?$/, "");
  }
  return "";
}

export function ogDescription(ev) {
  const parts = [];
  if (ev.host_name) parts.push("Hosted by " + ev.host_name);
  if (ev.event_date) {
    const d = new Date(ev.event_date + "T12:00:00Z");
    if (!isNaN(d)) {
      parts.push(d.toLocaleDateString("en-US", {
        weekday: "long",
        month: "long",
        day: "numeric",
        year: "numeric",
        timeZone: "UTC",
      }));
    }
  }
  const where = [ev.venue, cityOf(ev.address)].filter(Boolean).join(", ");
  if (where) parts.push(where);
  if (ev.status === "cancelled") parts.push("This event has been cancelled");
  return parts.join(" · ") || "You're invited — tap to view and RSVP.";
}

// Portrait uploads are stored as <slug>-p.jpg (1080x1350); landscape
// as <slug>.jpg (1200x630). The suffix is the dimension signal.
export function imageDimensions(image) {
  return /-p\.jpg($|[?#])/i.test(String(image || ""))
    ? { width: 1080, height: 1350 }
    : { width: 1200, height: 630 };
}

export function buildOgHtml({ title, description, image, url, imageWidth, imageHeight }) {
  const dims = imageDimensions(image);
  const iw = imageWidth || dims.width, ih = imageHeight || dims.height;
  const t = esc(title), d = esc(description), i = esc(image), u = esc(url);
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${t}</title>
<meta name="description" content="${d}">
<meta property="og:type" content="website">
<meta property="og:site_name" content="Send Invite">
<meta property="og:title" content="${t}">
<meta property="og:description" content="${d}">
<meta property="og:image" content="${i}">
<meta property="og:image:width" content="${iw}">
<meta property="og:image:height" content="${ih}">
<meta property="og:url" content="${u}">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="${t}">
<meta name="twitter:description" content="${d}">
<meta name="twitter:image" content="${i}">
<link rel="canonical" href="${u}">
<meta http-equiv="refresh" content="0;url=${u}">
<script>location.replace(${JSON.stringify(url)});</script>
</head>
<body>
<p>Opening your invitation… <a href="${u}">Tap here if it doesn't open</a>.</p>
</body>
</html>`;
}

async function fetchEvent(slug) {
  const base = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!base || !key) return null;
  const q = new URLSearchParams({
    slug: "eq." + slug,
    status: "in.(published,cancelled)",
    select: "slug,title,host_name,event_date,venue,address,photo_url,status,template_id",
    limit: "1",
  });
  const res = await fetch(base + "/rest/v1/events?" + q, {
    headers: { apikey: key, Authorization: "Bearer " + key },
  });
  if (!res.ok) return null;
  const rows = await res.json().catch(() => []);
  return Array.isArray(rows) && rows.length ? rows[0] : null;
}

// Link-preview / search crawlers that must receive the OG HTML (200).
const CRAWLER_UA =
  /whatsapp|facebookexternalhit|facebot|twitterbot|linkedinbot|slackbot|discordbot|telegrambot|applebot|googlebot|bingbot|pinterest|skypeuripreview|vkshare|redditbot|embedly|iframely/i;
// Recognisable human browsers: send them straight to the invite (302).
const BROWSER_UA =
  /mozilla\/.*(chrome|chromium|safari|firefox|edg|opr|opera|samsungbrowser|vivaldi|duckduckgo)/i;

export function isCrawler(userAgent) {
  return CRAWLER_UA.test(userAgent || "");
}

export function isBrowser(userAgent) {
  const ua = userAgent || "";
  return !isCrawler(ua) && BROWSER_UA.test(ua);
}

export async function handle(req) {
  const url = new URL(req.url);
  const slug = url.searchParams.get("e") || "";
  let page = GENERIC;
  if (/^[a-z0-9][a-z0-9-]{2,79}$/.test(slug)) {
    const ev = await fetchEvent(slug).catch(() => null);
    if (ev) {
      const photo = typeof ev.photo_url === "string" &&
          ev.photo_url.startsWith("https://")
        ? ev.photo_url
        : designPhotoUrl(ev.template_id);
      page = {
        title: ev.title + " — Send Invite",
        description: ogDescription(ev),
        image: photo,
        url: SITE + "/?e=" + encodeURIComponent(ev.slug),
      };
    }
  }
  const userAgent = req.headers.get("user-agent") || "";
  if (isBrowser(userAgent)) {
    // Human with a real browser: no markup flash, straight to the invite.
    return new Response(null, {
      status: 302,
      headers: {
        location: page.url,
        "cache-control": "public, max-age=300",
        vary: "User-Agent",
      },
    });
  }
  // Crawlers and unknown agents get the OG page; unknown agents also get
  // the meta-refresh/JS redirect inside it, so previews and humans both
  // end up in the right place.
  const headers = {
    "content-type": "text/html; charset=utf-8",
    "cache-control": "public, max-age=300",
    vary: "User-Agent",
  };
  if (req.method === "HEAD") return new Response(null, { headers });
  return new Response(buildOgHtml(page), { headers });
}

if (import.meta.main) {
  Deno.serve(handle);
}
