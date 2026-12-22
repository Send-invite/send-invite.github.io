// Node harness for worker.js — mocks Supabase REST fetch.
// Run: node worker.test.mjs
import worker, { handle } from "./worker.js";

let failures = 0;
function check(name, cond, extra = "") {
  console.log((cond ? "PASS" : "FAIL") + " " + name + (cond ? "" : " " + extra));
  if (!cond) failures++;
}

const EVENT = {
  slug: "mayu-turns-2-abc123",
  title: 'Mayu turns 2 <script>alert(1)</script>',
  host_name: "Manoj & Sai",
  event_date: "2027-01-17",
  venue: "Home",
  address: "123 Secret Street, Aubrey, TX 76227",
  photo_url:
    "https://nlqqukqwdgshzxorsrfh.supabase.co/storage/v1/object/public/invite-photos/u1/mayu.jpg",
  status: "published",
  template_id: "tpl3",
};

let fetchCalls = [];
globalThis.fetch = async (url, opts) => {
  fetchCalls.push({ url: String(url), opts });
  const u = new URL(url);
  const slug = (u.searchParams.get("slug") || "").replace("eq.", "");
  const rows = slug === EVENT.slug ? [EVENT] : [];
  return {
    ok: true,
    status: 200,
    json: async () => rows,
  };
};

const req = (path, ua, method = "GET") =>
  new Request("https://send-invite-preview.example.workers.dev" + path, {
    method,
    headers: ua ? { "user-agent": ua } : {},
  });

const WHATSAPP = "WhatsApp/2.23.20.0 A";
const FACEBOOK = "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)";
const CHROME =
  "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1";

// 1. WhatsApp crawler gets real text/html + correct OG.
let res = await handle(req("/invite?e=" + EVENT.slug, WHATSAPP));
let body = await res.text();
check("whatsapp 200", res.status === 200);
check(
  "whatsapp content-type text/html",
  (res.headers.get("content-type") || "").startsWith("text/html"),
  res.headers.get("content-type"),
);
check(
  "og:title hosted by (escaped)",
  body.includes(
    'property="og:title" content="Mayu turns 2 &lt;script&gt;alert(1)&lt;/script&gt; — hosted by Manoj &amp; Sai"',
  ),
);
check("no raw script injection", !body.includes("<script>alert(1)</script>"));
check(
  "og:description date+venue+city",
  body.includes("Sunday, January 17, 2027") && body.includes("Home, Aubrey"),
);
check("privacy: no street address", !body.includes("123 Secret Street"));
check("privacy: no ZIP", !body.includes("76227"));
check("og:image host photo", body.includes('property="og:image" content="' + EVENT.photo_url + '"'));
check("og:image landscape dims 1200x630",
  body.includes('property="og:image:width" content="1200"') &&
  body.includes('property="og:image:height" content="630"'));
check(
  "og:url canonical invite",
  body.includes('property="og:url" content="https://send-invite.github.io/?e=' + EVENT.slug + '"'),
);
check("cache headers", res.headers.get("cache-control") === "public, max-age=300" &&
  res.headers.get("vary") === "User-Agent");

// 2. Facebook crawler via /?e= also works.
res = await handle(req("/?e=" + EVENT.slug, FACEBOOK));
check("facebook /?e= 200 html", res.status === 200 &&
  (res.headers.get("content-type") || "").startsWith("text/html"));

// 3. Browser gets 302 to invite page, no HTML.
res = await handle(req("/invite?e=" + EVENT.slug, CHROME));
check("browser 302", res.status === 302);
check(
  "browser location",
  res.headers.get("location") === "https://send-invite.github.io/?e=" + EVENT.slug,
);

// 4. Unknown UA gets OG html + meta refresh.
res = await handle(req("/invite?e=" + EVENT.slug, "SomeRandomBot/1.0"));
body = await res.text();
check("unknown UA 200 html + refresh", res.status === 200 && body.includes('http-equiv="refresh"'));

// 5. Unknown/draft slug: crawler generic OG, browser home.
res = await handle(req("/invite?e=does-not-exist-123", WHATSAPP));
body = await res.text();
check("unknown slug generic OG", res.status === 200 &&
  body.includes("Send Invite — Celebrate Every Moment") &&
  body.includes("og-default.png"));
res = await handle(req("/invite?e=does-not-exist-123", CHROME));
check("unknown slug browser -> home", res.status === 302 &&
  res.headers.get("location") === "https://send-invite.github.io/");

// 6. Invalid slug never hits Supabase.
fetchCalls = [];
res = await handle(req("/invite?e=" + encodeURIComponent("../../etc"), WHATSAPP));
check("invalid slug no fetch", fetchCalls.length === 0 && res.status === 200);

// 7. No photo -> design stock photo; bad template -> og-default.
const origFetch = globalThis.fetch;
globalThis.fetch = async () => ({
  ok: true,
  json: async () => [{ ...EVENT, photo_url: null }],
});
res = await handle(req("/invite?e=" + EVENT.slug, WHATSAPP));
body = await res.text();
check("no photo -> design-photos tpl3", body.includes("/design-photos/tpl3.jpg"));
globalThis.fetch = async () => ({
  ok: true,
  json: async () => [{ ...EVENT, photo_url: "http://evil.example/x.jpg", template_id: "tpl99" }],
});
res = await handle(req("/invite?e=" + EVENT.slug, WHATSAPP));
body = await res.text();
check("non-https photo + bad tpl -> og-default", body.includes("og-default.png") &&
  !body.includes("evil.example"));
globalThis.fetch = origFetch;

// 8. Supabase down -> generic preview, no crash.
globalThis.fetch = async () => { throw new Error("down"); };
res = await handle(req("/invite?e=" + EVENT.slug, WHATSAPP));
body = await res.text();
check("supabase down generic", res.status === 200 && body.includes("Send Invite —"));
globalThis.fetch = origFetch;

// 9. Method/path guards + HEAD.
res = await handle(req("/invite?e=" + EVENT.slug, WHATSAPP, "POST"));
check("POST 405", res.status === 405);
res = await handle(req("/admin", WHATSAPP));
check("unknown path 404", res.status === 404);
res = await handle(req("/invite?e=" + EVENT.slug, WHATSAPP, "HEAD"));
check("HEAD 200 empty html headers", res.status === 200 &&
  (res.headers.get("content-type") || "").startsWith("text/html") &&
  (await res.text()) === "");

// 10. Default export shape (Workers module syntax).
check("default export fetch", typeof worker.fetch === "function");

// 11. Portrait photo (-p.jpg) -> og:image portrait file + 1080x1350 dims.
globalThis.fetch = async () => ({
  ok: true,
  json: async () => [{
    ...EVENT,
    photo_url: EVENT.photo_url.replace("mayu.jpg", "mayu-p.jpg"),
  }],
});
res = await handle(req("/invite?e=" + EVENT.slug, WHATSAPP));
body = await res.text();
check("og:image portrait file", body.includes("mayu-p.jpg"));
check("og:image portrait dims 1080x1350",
  body.includes('property="og:image:width" content="1080"') &&
  body.includes('property="og:image:height" content="1350"'), body);
globalThis.fetch = origFetch;

console.log(failures ? `\n${failures} FAILURE(S)` : "\nALL PASS");
process.exit(failures ? 1 : 0);
