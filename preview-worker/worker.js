// Send Invite — shared-link preview proxy (Cloudflare Worker).
//
// GET /invite?e=<slug>   (also /?e=<slug>)
//
// Why this exists: Supabase Edge Functions on *.supabase.co rewrite
// GET text/html responses to text/plain (anti-phishing), so WhatsApp /
// Facebook / iMessage crawlers never parse the Open Graph tags and the
// link preview is broken even though the tags and photo are correct.
// This Worker serves the same OG page as real text/html.
//
// Behaviour:
//   - Link-preview crawlers  -> 200 text/html with per-event OG/Twitter
//     tags (title, host, date, venue/city, photo).
//   - Regular browsers       -> 302 straight to the real invite page.
//   - Unknown user agents    -> OG page with meta-refresh/JS redirect,
//     so unrecognised preview bots still work and humans still land.
//   - Draft / unknown slug   -> generic Send Invite preview; browsers
//     are redirected to the home page.
//
// Privacy: preview text contains only what the host published — title,
// host, date, venue + city, photo. Never guest names, counts, emails,
// or the full street address. Data comes from Supabase REST with the
// anon (public) key; Row Level Security only exposes published /
// cancelled events to anon, so this key is safe to embed (it is the
// same key already shipped in index.html). NEVER put the service_role
// key here.

const SITE = "https://send-invite.github.io";
const SUPABASE_URL = "https://nlqqukqwdgshzxorsrfh.supabase.co";
const SUPABASE_ANON_KEY =
  "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Im5scXF1a3F3ZGdzaHp4b3JzcmZoIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTc4NzM4NDcsImV4cCI6MjExMzQ0OTg0N30.0Tiy7_1ipVyZ8_uiSUiKLwLbMjkqy0I0SFNhJDnJAJY";
const DEFAULT_IMAGE = SITE + "/og-default.png";
// Design stock photos in our own public bucket, used when the host has
// not uploaded their own photo (tpl1.jpg … tpl33.jpg).
const DESIGN_PHOTO_BASE =
  SUPABASE_URL + "/storage/v1/object/public/design-photos/";

const GENERIC = {
  title: "Send Invite — Celebrate Every Moment. Invite Everyone.",
  description:
    "Create beautiful invitations, share them anywhere, and collect RSVPs free.",
  image: DEFAULT_IMAGE,
  url: SITE + "/",
};

export function designPhotoUrl(templateId) {
  return /^tpl([1-9]|[12][0-9]|3[0-3])$/.test(templateId || "")
    ? DESIGN_PHOTO_BASE + templateId + ".jpg"
    : DEFAULT_IMAGE;
}

export function esc(v) {
  return String(v ?? "").replace(/[&<>"']/g, (c) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    '"': "&quot;",
    "'": "&#39;",
  }[c]));
}

// City only — the street address must never leak into a preview.
export function cityOf(address) {
  const parts = String(address || "").split(",").map((x) => x.trim())
    .filter(Boolean);
  if (parts.length >= 3) return parts[parts.length - 2];
  if (parts.length === 2) {
    return parts[1].replace(/\s+[A-Z]{2}(\s+\d{5}(-\d{4})?)?$/, "");
  }
  return "";
}

export function ogTitle(ev) {
  return ev.host_name
    ? ev.title + " — hosted by " + ev.host_name
    : String(ev.title || GENERIC.title);
}

export function ogDescription(ev) {
  const parts = [];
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
  parts.push("Tap to view your invitation and RSVP.");
  return parts.join(" · ");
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
  const q = new URLSearchParams({
    slug: "eq." + slug,
    status: "in.(published,cancelled)",
    select:
      "slug,title,host_name,event_date,venue,address,photo_url,status,template_id",
    limit: "1",
  });
  const res = await fetch(SUPABASE_URL + "/rest/v1/events?" + q, {
    headers: {
      apikey: SUPABASE_ANON_KEY,
      Authorization: "Bearer " + SUPABASE_ANON_KEY,
    },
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

export async function handle(request) {
  const url = new URL(request.url);
  if (url.pathname !== "/invite" && url.pathname !== "/") {
    return new Response("Not found", {
      status: 404,
      headers: { "content-type": "text/plain; charset=utf-8" },
    });
  }
  if (request.method !== "GET" && request.method !== "HEAD") {
    return new Response("Method not allowed", {
      status: 405,
      headers: { allow: "GET, HEAD" },
    });
  }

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
        title: ogTitle(ev),
        description: ogDescription(ev),
        image: photo,
        url: SITE + "/?e=" + encodeURIComponent(ev.slug),
      };
    }
  }

  const userAgent = request.headers.get("user-agent") || "";
  if (isBrowser(userAgent)) {
    return new Response(null, {
      status: 302,
      headers: {
        location: page.url,
        "cache-control": "public, max-age=300",
        vary: "User-Agent",
      },
    });
  }

  // Crawlers and unknown agents get the OG page as real text/html —
  // the whole point of this Worker. Unknown agents also get the
  // meta-refresh/JS redirect inside it.
  const headers = {
    "content-type": "text/html; charset=utf-8",
    "cache-control": "public, max-age=300",
    vary: "User-Agent",
  };
  if (request.method === "HEAD") return new Response(null, { headers });
  return new Response(buildOgHtml(page), { headers });
}

export default {
  fetch(request) {
    return handle(request);
  },
};
