# Send Invite — link-preview proxy (Cloudflare Worker)

## Why

Shared invite links need per-event Open Graph tags so WhatsApp /
Facebook / iMessage show the event photo + title. The original
endpoint is a Supabase Edge Function
(`supabase/functions/invite/index.ts`), but **Supabase rewrites GET
`text/html` responses to `text/plain` on `*.supabase.co`**
(anti-phishing), so crawlers never parse the OG tags and previews
come out blank/generic — even though the tags and photo are correct.
Regular browsers still work there (the function 302-redirects them),
which is why the invite page itself opens fine.

This Worker serves the identical OG page as real
`text/html; charset=utf-8` from a `workers.dev` domain, which
crawlers accept. Free tier is plenty (100k requests/day; previews
are tiny and cached 5 minutes).

## What it does

`GET /invite?e=<slug>` (also `/?e=<slug>`):

| Visitor | Response |
|---|---|
| Preview crawler (WhatsApp, Facebook, X, Slack, Discord, Telegram, iMessage/Applebot, Google/Bing, Pinterest, …) | `200 text/html` OG/Twitter tags: “<title> — hosted by <host>”, date · venue, city, photo (host upload → design stock photo → `og-default.png`) |
| Regular browser | `302` to `https://send-invite.github.io/?e=<slug>` |
| Unknown user agent | OG page + meta-refresh redirect (preview-safe) |
| Draft / unknown slug | Generic Send Invite preview; browsers go home |

Privacy: preview text never includes guest names, counts, emails, or
the street address (venue + city only). It reads Supabase REST with
the public anon key — Row Level Security only exposes
published/cancelled events to anon. Never add the service_role key.

## Deploy (free, ~5 minutes, one time)

You need a free Cloudflare account: <https://dash.cloudflare.com/sign-up>
(no card required for Workers free tier).

**Option A — Wrangler CLI (recommended):**

```bash
cd preview-worker
npx wrangler login     # opens browser, authorize
npx wrangler deploy
```

**Option B — Dashboard paste:**

1. Cloudflare dashboard → **Workers & Pages → Create → Worker**.
2. Name it `send-invite-preview`, deploy the hello-world, then
   **Edit code**, replace everything with the contents of
   [`worker.js`](./worker.js), **Deploy**.

Either way you get a URL like:

```
https://send-invite-preview.<your-subdomain>.workers.dev
```

Test it (replace slug):

```bash
# Crawler view — must be text/html with og:title / og:image
curl -sI -A "WhatsApp/2.0" \
  "https://send-invite-preview.<your-subdomain>.workers.dev/invite?e=mayu-turns-2-5u38wal0"
curl -s -A "WhatsApp/2.0" \
  "https://send-invite-preview.<your-subdomain>.workers.dev/invite?e=mayu-turns-2-5u38wal0" | grep og:

# Browser view — must 302 to send-invite.github.io/?e=...
curl -sI -A "Mozilla/5.0 Chrome/120 Safari/537.36" \
  "https://send-invite-preview.<your-subdomain>.workers.dev/invite?e=mayu-turns-2-5u38wal0"
```

## Then point the app at it

In `../index.html`, change one line and push (GitHub Pages redeploys):

```js
SHARE_PREVIEW_BASE: "https://send-invite-preview.<your-subdomain>.workers.dev/invite",
```

New shares then use the Worker. Note WhatsApp/Facebook cache
previews per URL — old links already sent keep their cached (broken)
preview; re-share the new link (appending `&v=2` also busts caches
when testing).

## Tests

```bash
node worker.test.mjs   # mocked Supabase; crawler/browser/privacy/escaping
```

## Alternative: Deno Deploy

The same code runs on Deno Deploy (also free) with two tweaks: add
`Deno.serve(handle)` at the bottom (export `handle` already exists)
and rename to `main.ts`/`main.js`. Cloudflare is preferred here:
no cold-start surprises for crawlers and a stable `workers.dev` URL.
