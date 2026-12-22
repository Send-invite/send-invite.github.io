// Tests for the invite link-preview function UA routing.
// Run: deno test supabase/functions/invite/index.test.ts
// (No Supabase env vars needed: unknown slugs use the generic preview.)

import { buildOgHtml, handle, imageDimensions, isBrowser, isCrawler } from "./index.ts";

function assert(cond, msg) {
  if (!cond) throw new Error("assert failed: " + msg);
}

const CRAWLERS = [
  "WhatsApp/2.23.20.0",
  "facebookexternalhit/1.1",
  "Facebot",
  "Twitterbot/1.0",
  "LinkedInBot/1.0",
  "Slackbot-LinkExpanding 1.0",
  "Discordbot/2.0",
  "TelegramBot (like TwitterBot)",
  "Applebot/0.1",
  "Googlebot/2.1",
  "bingbot/2.0",
  "Pinterest/0.2",
  "SkypeUriPreview Preview/0.5",
  "vkShare; +http://vk.com/dev/Share",
  "redditbot/1.0",
  "Embedly/0.2",
  "Iframely/1.3",
];

const BROWSERS = [
  "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
  "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/120.0 Mobile Safari/537.36",
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0 Safari/537.36 Edg/120.0",
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 14.0; rv:121.0) Gecko/20100101 Firefox/121.0",
];

function req(ua, method = "GET") {
  return new Request(
    "https://example.supabase.co/functions/v1/invite?e=does-not-exist",
    { method, headers: { "user-agent": ua } },
  );
}

Deno.test("crawler UAs are recognised and not treated as browsers", () => {
  for (const ua of CRAWLERS) {
    assert(isCrawler(ua), ua);
    assert(!isBrowser(ua), ua);
  }
});

Deno.test("browser UAs are recognised and not treated as crawlers", () => {
  for (const ua of BROWSERS) {
    assert(isBrowser(ua), ua);
    assert(!isCrawler(ua), ua);
  }
});

Deno.test("unknown UA is neither crawler nor browser", () => {
  assert(!isCrawler("curl/8.0") && !isBrowser("curl/8.0"), "curl");
  assert(!isCrawler("") && !isBrowser(""), "empty");
});

Deno.test("browsers get a 302 to the invite page", async () => {
  const res = await handle(req(BROWSERS[0]));
  assert(res.status === 302, "status " + res.status);
  assert(
    res.headers.get("location") === "https://send-invite.github.io/",
    "location " + res.headers.get("location"),
  );
  assert(res.headers.get("vary") === "User-Agent", "vary header");
});

Deno.test("crawlers get OG HTML 200", async () => {
  const res = await handle(req("WhatsApp/2.0"));
  assert(res.status === 200, "status " + res.status);
  const body = await res.text();
  assert(body.includes('property="og:title"'), "og:title present");
  assert(body.includes("og-default.png"), "default image present");
});

Deno.test("unknown agents get OG HTML with meta-refresh redirect", async () => {
  const res = await handle(req("curl/8.0"));
  assert(res.status === 200, "status " + res.status);
  const body = await res.text();
  assert(body.includes('http-equiv="refresh"'), "meta refresh present");
});

Deno.test("HEAD: crawler gets headers only, browser gets 302", async () => {
  const c = await handle(req("WhatsApp/2.0", "HEAD"));
  assert(c.status === 200 && (await c.text()) === "", "crawler HEAD");
  const b = await handle(req(BROWSERS[1], "HEAD"));
  assert(b.status === 302, "browser HEAD status " + b.status);
});

Deno.test("og:image dimensions follow photo orientation suffix", () => {
  const base = "https://example.supabase.co/storage/v1/object/public/invite-photos/u1/party";
  assert(imageDimensions(base + ".jpg").width === 1200, "landscape w");
  assert(imageDimensions(base + ".jpg").height === 630, "landscape h");
  assert(imageDimensions(base + "-p.jpg").width === 1080, "portrait w");
  assert(imageDimensions(base + "-p.jpg").height === 1350, "portrait h");
  const html = buildOgHtml({
    title: "T", description: "D", image: base + "-p.jpg", url: "https://x/",
  });
  assert(html.includes('property="og:image:width" content="1080"'), "og w");
  assert(html.includes('property="og:image:height" content="1350"'), "og h");
});
