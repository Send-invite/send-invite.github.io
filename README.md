# Send Invite

**Celebrate Every Moment. Invite Everyone.**

Send Invite is a free online invitation platform: pick a design, add your
event details, share one link anywhere (WhatsApp, text, email, QR code), and
collect RSVPs — no subscription, no per-guest fees, and guests never need an
account.

Live site: **https://send-invite.github.io/**

## Features

- **33 original invitation designs** across birthdays, weddings, baby and
  bridal showers, anniversaries, graduations, housewarmings, holidays, kids'
  parties, and corporate events — with search and category filters. Every
  design shows a realistic preview with example details and a stock
  photo; tapping one opens a full preview before you commit. Example
  details are never copied into your own event.
- **Invitation studio** with live preview, accent colors, fonts, and an
  optional event photo with a built-in crop tool (drag, pinch, or zoom
  slider; Landscape 1200×630 or Portrait 1080×1350 frame, auto-detected
  from the photo and switchable in the dialog; "Adjust crop" re-frames it
  later). The invite page, thumbnails, and link preview adapt to the
  chosen orientation. The photo becomes the invite thumbnail (dashboard,
  studio, invite page) and the **shared-link preview image** on WhatsApp,
  Facebook, iMessage, and X. A "Link preview" card in the studio and on the
  event page shows exactly how the shared link will look.
- **Complete event details**: date/time, venue, address with automatic map
  link, virtual meeting link, dress code, RSVP deadline, and contact info.
- **Share anywhere**: WhatsApp, email, copy link, native share sheet, and a
  QR code for print. Shared links carry the event photo and title as the
  preview card (see "Link previews" below).
- **Simple navigation**: Designs, Create Invitation, and My Events. There
  is no separate sign-in button — My Events and Create Invitation ask you
  to sign in when logged out and take you straight there after login.
  Sign-out lives on the My Events dashboard.
- **Public invite page** for guests — countdown timer, directions,
  Add to Google Calendar / downloadable `.ics`, and an RSVP form
  (yes / maybe / no, adults & kids counts, meal preference, dietary notes,
  message to the host). No guest account required. Guests see only the
  invitation and their own RSVP form — never who else is invited, other
  RSVPs, or attendance counts.
- **Host dashboard** (sign-in required): only your own events, invited /
  yes / no / maybe / pending, adults coming, kids coming, total headcount
  and +1s at a glance, guest list with CSV import/export and
  duplicate protection, and RSVP export to CSV.
- **Draft / published / cancelled** states — drafts are never public;
  cancelled events show guests a clear notice.
- **Private by design**: guest lists and RSVP details are visible only to
  the host. Logged-out visitors see no event lists at all; the only event a
  guest can open is the single published invitation behind the link they
  were sent.
- **Mobile-first and accessible**: responsive layout, labelled forms,
  keyboard focus states, and reduced-motion-friendly static design.

## How it works

Send Invite is a single static page (`index.html`, no build step) hosted on
GitHub Pages, backed by [Supabase](https://supabase.com) for accounts and
data (Postgres + Row Level Security). Hosts sign up with email and
password; published invitations get an unguessable link; guests RSVP from
their own phones and responses appear in the host's dashboard.

## Tech stack

| Layer | Choice |
| --- | --- |
| Frontend | Vanilla HTML/CSS/JS, single file, no build step |
| Hosting | GitHub Pages (this repo: `send-invite/send-invite.github.io`) |
| Backend | Supabase free tier — Auth, Postgres, Row Level Security, Storage, Edge Functions |
| Libraries | `@supabase/supabase-js` (pinned), `qrcodejs` (pinned) via CDN |

## Self-hosting / running your own copy

1. Fork or copy this repo and enable **Settings → Pages → Deploy from a
   branch → `main` / (root)**.
2. Create a free [Supabase](https://supabase.com/dashboard) project.
3. In the Supabase **SQL Editor**, run the full contents of
   [`supabase-schema.sql`](./supabase-schema.sql) once. It creates the
   `profiles`, `events`, `guests`, and `rsvps` tables with indexes,
   constraints, and all Row Level Security policies, plus the public
   `invite-photos` storage bucket for event photos.
   (Existing projects — especially any created from an earlier schema
   version, where `events`/`rsvps` may be missing current columns such
   as `title`, `status`, `photo_url`, `party_size`, `adults_count` —
   run [`migrations/2026-12-21-schema-reconcile.sql`](./migrations/2026-12-21-schema-reconcile.sql)
   in the SQL Editor instead. It is idempotent and defensive: it adds
   every missing column, backfills from old column names
   (`guests_count`/`attending`, …), re-asserts constraints, RLS
   policies, grants, triggers, and both storage buckets, and deletes
   nothing. It supersedes `2026-12-21-adults-count.sql`.)
4. In **Project Settings → API**, copy the **Project URL** and the
   **anon/public key**, and paste them into the `CONFIG` block at the top
   of `index.html` (`SUPABASE_URL`, `SUPABASE_ANON_KEY`).
   - The anon key is public-safe: it only identifies the project, and Row
     Level Security decides what it can read or write.
   - **Never** put the `service_role` key in frontend code or in this repo —
     it bypasses Row Level Security entirely.
5. In **Authentication → URL Configuration**, set your site URL and add it
   (plus `http://localhost:8000/` for local development) as redirect URLs,
   so confirmation and password-reset emails return to the right place.
6. Deploy the link-preview Edge Function (below).
7. Push to `main`; GitHub Pages redeploys automatically.

## Link previews (photo + title on WhatsApp etc.)

Chat/social crawlers don't run JavaScript, so the static invite page alone
can't give them per-event preview tags. Shared links therefore go through
a small Supabase Edge Function,
[`supabase/functions/invite/index.ts`](./supabase/functions/invite/index.ts),
which returns Open Graph tags (event title, host/date/venue, and the event
photo) to link-preview crawlers (WhatsApp, Facebook, X, Slack, …),
HTTP-302-redirects regular browsers straight to the real invite page,
and serves the Open Graph page with a meta-refresh redirect to unknown
agents so previews keep working.

Deploy it once:

```bash
supabase functions deploy invite --no-verify-jwt
```

**`--no-verify-jwt` is critical** — guests and preview crawlers are
unauthenticated. (Dashboard alternative: Edge Functions → `invite` →
deploy the file, then turn **Verify JWT** off.) The function reads
`SUPABASE_URL` / `SUPABASE_SERVICE_ROLE_KEY` from the Edge runtime
environment automatically; never hardcode keys in it.

The app's `CONFIG.SHARE_PREVIEW_BASE` points at the deployed function
(`https://<project-ref>.supabase.co/functions/v1/invite`). If you don't
deploy it, set `SHARE_PREVIEW_BASE: ""` in `index.html` and shared links
fall back to the direct invite URL (previews then show the generic
`og-default.png` image). Events without a photo also use
`og-default.png` as their preview image.

> **Known limitation (verified Dec 21, 2026):** Supabase rewrites GET
> `text/html` Edge Function responses to `text/plain` on
> `*.supabase.co` (anti-phishing), so WhatsApp/Facebook crawlers don't
> parse the OG tags from the function URL and previews are
> blank/generic, even though the tags and photo are correct. Browsers
> are unaffected (302). The fix is the free Cloudflare Worker in
> [`preview-worker/`](./preview-worker/README.md), which serves the
> same OG page as real `text/html`. Deploy it, then set
> `CONFIG.SHARE_PREVIEW_BASE` to
> `https://send-invite-preview.<subdomain>.workers.dev/invite` and push.
> Until then, shared-link previews will not show the event photo.

Event photos are uploaded to the public `invite-photos` storage bucket
(`<user-id>/<event-slug>.jpg` landscape, `<event-slug>-p.jpg` portrait —
the suffix tells the preview worker the og:image dimensions) so preview
crawlers can fetch them; hosts
can only write inside their own folder. Anyone with the invite link can
see the photo — that's the point of a link preview — but guest lists,
RSVPs, and counts stay host-only, and preview text never includes guest
names, counts, emails, or the full street address.

Local development: `python3 -m http.server 8000` in this folder, then open
<http://localhost:8000>. (Use a local server rather than `file://` so auth
redirects behave as they do in production.)

`.env.example` documents the two config values for reference; a static
site cannot read `.env` files, so the real values live in `CONFIG`.

## Security notes

- **Row Level Security is the security boundary.** Hosts can access only
  their own events, guests, and RSVPs; anonymous visitors can read only
  published/cancelled events (by link) and insert RSVPs only for published
  events before the deadline; guest lists and RSVP details are never
  publicly readable.
- All user content is HTML-escaped before rendering; external links must be
  `https://`; CSV exports guard against spreadsheet formula injection;
  calendar files escape user text per RFC 5545.
- Published invite links are unguessable but not secret — anyone with the
  link can view that invitation. Don't publish details you wouldn't share
  with someone the link gets forwarded to.
- The app sends no invitation or reminder emails; hosts share links
  themselves. Account confirmation and password-reset emails are handled by
  the auth provider.

## Operational notes

- Free-tier infrastructure has real limits (database size, auth email rate,
  bandwidth) and free Supabase projects pause after inactivity — if invite
  links stop loading, check the Supabase dashboard and unpause the project.
  Nothing is unlimited; verify current limits with each provider.
- There are no automatic backups on the free tier — hosts can export guest
  lists and RSVPs to CSV from the dashboard.

## Files

| File | Purpose |
| --- | --- |
| `index.html` | The entire app (UI + backend client). |
| `og-default.png` | Default 1200×630 shared-link preview image (events without a photo). |
| `supabase-schema.sql` | Database schema, constraints, RLS policies, and photo bucket. Run once in the Supabase SQL Editor. |
| `migrations/` | Incremental SQL for existing projects. `2026-12-21-schema-reconcile.sql` brings any earlier schema version up to current (run this one); the others are the original incremental steps. |
| `supabase/functions/invite/index.ts` | Edge Function serving Open Graph link previews to crawlers + 302 redirect for browsers. Deploy with `--no-verify-jwt`; tests in `index.test.ts` (`deno test`). |
| `SETUP-CHECKLIST.md` | Owner checklist: what's live and what remains. |
| `.env.example` | Reference for the two config values (not read by the site). |
| `README.md` | This file. |


## Design photos

Design preview photos are free stock photos from
[Pexels](https://www.pexels.com) (Pexels License — free to use, attribution
not required), downloaded once and stored in our own Supabase public bucket
`design-photos` (`tpl1.jpg` … `tpl33.jpg`, 800×500 JPEG). The site never
hotlinks external image hosts; previews, published invites without a host
photo, and shared-link preview images all load from our bucket, with the
original SVG motif artwork as fallback if an image fails to load.

Provenance for every photo (source page, photographer, size) is in
`design-photos/MANIFEST.md` / `manifest.json`. To replace a design's photo:
Supabase Dashboard → Storage → `design-photos` → upload a new `tpl<N>.jpg`
with the same filename. The bucket is public-read only; there are no
write policies for site users — uploads happen via the dashboard or
service role only (see `migrations/2026-12-21-design-photos.sql`).

## Account deletion

Hosts can delete their own account from **My Events → Delete account**
(type `DELETE` to confirm). This calls the
[`delete-account` Edge Function](./supabase/functions/delete-account/index.ts),
which verifies the caller's JWT, deletes their uploaded photos, then
deletes the auth user — database cascades remove their profile, events,
guests, and RSVPs. Only the signed-in caller's account can be deleted;
no user id is accepted from the request.

Deploy it once:

```bash
supabase functions deploy delete-account
```

**Verify JWT must stay ON for this function** (the default) — the
opposite of the `invite` preview function. Dashboard alternative:
Edge Functions → `delete-account` → deploy the file, and confirm
**Verify JWT** is on. No extra secrets are needed: `SUPABASE_URL`,
`SUPABASE_ANON_KEY`, and `SUPABASE_SERVICE_ROLE_KEY` are injected by
the Edge runtime automatically. Never put the service-role key in this
repo or in frontend code.

## Automatic cleanup (60 days after the event)

Invitations are automatically deleted 60 days after the event date,
including guest list, RSVPs and photo. This is disclosed in the Privacy
Policy, Terms, studio, and My Events dashboard. Drafts with no event
date untouched for 90+ days are also removed (defensive; the app
requires a date).

Mechanism (free tier): `pg_cron` runs daily at 03:17 UTC and, via
`pg_net`, invokes the
[`cleanup-expired` Edge Function](./supabase/functions/cleanup-expired/index.ts)
with the service_role key read from Supabase Vault. The function removes
uploaded photos through the Storage API first (deleting `storage.objects`
rows in SQL would orphan the photo bytes in S3), then deletes the event
rows — guests/RSVPs cascade. Batch limit 500/day, oldest first;
idempotent; a photo-removal failure aborts the run and retries the next
day. Only a caller presenting the exact service_role key can trigger it,
and the expiry criteria are fixed in code.

Deploy once, in order:

1. Deploy the function with **Verify JWT ON** (the default):
   `supabase functions deploy cleanup-expired` (or via Dashboard →
   Edge Functions).
2. Store the service_role key in Vault (Dashboard → Project Settings →
   API for the key; SQL Editor for
   `select vault.create_secret('<service_role key>', 'send_invite_service_role_key');`
   — paste the key only there, never commit it).
3. Run [`migrations/2026-12-21-auto-cleanup.sql`](./migrations/2026-12-21-auto-cleanup.sql)
   in the SQL Editor (idempotent). Verification queries are commented at
   the bottom of that file; function logs show a daily counts line.
