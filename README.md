# Send Invite

A free Evite alternative: create a beautiful event invitation, share one link,
and collect RSVPs — no paywall, no ads, no per-guest fees. It is a single
static page (`index.html`) hosted on GitHub Pages, with [Supabase](https://supabase.com) (free tier) as the
primary backend for accounts and shared RSVP data.

Live site: **https://send-invite.github.io/** (repo
`send-invite/send-invite.github.io`). Tagline: *Celebrate Every Moment.
Invite Everyone.*

## Two modes

### Demo mode (fallback until Supabase is configured)

With no Supabase configured, Send Invite runs entirely in the browser:

- Events, guests, and RSVPs are stored in `localStorage` on that one device.
- Everything works — create, customize, preview, RSVP, guest list — so you
  can try the full flow immediately.
- **Limits:** data lives only in that browser. A link you share will not show
  your event on someone else's phone, and clearing browser data erases it.
  Demo mode is for trying it out, not for a real party.

### Connected mode (Supabase — the real backend)

Once you paste a Supabase Project URL + anon key into the `CONFIG` block in
`index.html` (steps below), the same page becomes a real multi-user app:

- Hosts sign up / log in (Supabase Auth) and their events are stored in
  Postgres.
- Published events get a public link anyone can open without an account.
- Guests RSVP from their own phones; responses land in the host's dashboard.
- Row Level Security keeps drafts, guest lists, and RSVP details private to
  the host (see Security notes).

## Features

- Create events with title, host, category, date/time, venue, address +
  maps link, virtual link, description, dress code, RSVP deadline, contact.
- Templates with accent color and font choices, plus an event photo.
- Draft / published / cancelled status — only published events are public.
- Guest list management (name, email, phone, group) per event.
- RSVP form: yes / no / maybe, party size (1–20), attendee names, children
  count, meal preference, dietary notes, and a comment for the host.
- Share via link (WhatsApp, text, email — anything that carries a URL).
- Works on phones; no app install for guests.

## Run locally

No build step, no dependencies. From this folder:

```bash
python3 -m http.server 8000
```

Then open <http://localhost:8000>. (Opening `index.html` directly as a
`file://` URL mostly works for demo mode, but a local server matches how
GitHub Pages and Supabase auth redirects behave, so prefer the server.)

## Deploy to GitHub Pages

Target repo: **send-invite/send-invite.github.io** (the org root site).

1. Push the files in this folder (`index.html`, `README.md`,
   `supabase-schema.sql`, `SETUP-CHECKLIST.md`, `.env.example`) to the
   `main` branch of `send-invite/send-invite.github.io` (create that repo
   in the `send-invite` org first if it doesn't exist yet).
2. On GitHub, open the repo → **Settings → Pages**.
3. Under **Build and deployment**, set **Source: Deploy from a branch**,
   **Branch: `main`**, folder **`/ (root)`**, then **Save**.
4. Wait a minute or two, then visit the site:

   **https://send-invite.github.io/**

   Because the repo is named `send-invite.github.io` inside the
   `send-invite` org, Pages serves it at the root of that subdomain — no
   path suffix. The app itself uses only relative URLs.

Every later push to `main` redeploys automatically.

## Supabase setup (optional, free tier)

1. Create a free project at <https://supabase.com/dashboard> (pick a region
   near you; save the database password somewhere safe — you won't need it
   for this app, but Supabase may ask for it later).
2. Open **SQL Editor → New query**, paste the entire contents of
   [`supabase-schema.sql`](./supabase-schema.sql), and click **Run**. This
   creates the `profiles`, `events`, `guests`, and `rsvps` tables, indexes,
   triggers, and all Row Level Security policies.
3. Go to **Project Settings → API** and copy:
   - **Project URL** (looks like `https://<ref>.supabase.co`)
   - **anon public key** (the long key labeled `anon` / `public`)
4. Paste both into the `CONFIG` block near the top of `index.html`
   (`SUPABASE_URL` and `SUPABASE_ANON_KEY`), then commit and push.

   > The **anon key is public-safe**: it only identifies your project, and
   > Row Level Security decides what it can actually read or write. It is
   > designed to ship in frontend code. The **`service_role` key is the
   > opposite** — it bypasses RLS completely. Never put it in `index.html`,
   > in this repo, or in any file you share.
5. Go to **Authentication → URL Configuration** and add **Redirect URLs**
   for both environments, so email confirmation / magic links return to the
   right place:
   - `https://send-invite.github.io/`
   - `http://localhost:8000/`
6. Test: sign up on the live site, create and publish an event, open its
   link in a private/incognito window (or on your phone), and RSVP as a
   guest. The RSVP should appear in the host view.

`.env.example` in this repo is reference-only documentation of the two
config values — a static GitHub Pages site cannot read `.env` files, so the
real values live in `CONFIG` in `index.html`.

## Honest free-tier limits

Free tiers change; **check the current limits** on each provider's pricing
page before relying on these numbers. Nothing here is unlimited.

**Supabase free tier** (as of writing, roughly):

- ~500 MB database storage, ~1 GB file storage, ~50,000 monthly active
  auth users — plenty for personal events, not for a public launch.
- **Free projects pause after a period of inactivity** (about a week).
  A paused project serves no data until you unpause it from the dashboard,
  so if an invite link suddenly stops loading, check the Supabase dashboard
  first. Using the app regularly keeps it awake.
- No automatic backups on the free tier — export anything you can't lose.

**GitHub Pages:**

- Static hosting only: no server code, no secrets, no custom headers.
- Soft limits apply (site size, bandwidth around 100 GB/month, build rate);
  fine for invitations, not a file-hosting service.
- Public repo = public source. Anything committed is visible to everyone,
  which is another reason the `service_role` key must never be committed.

**Email sending is not included.** Supabase's built-in auth email is
rate-limited and meant for confirmation/reset messages, not invitations.
Send Invite deliberately sends no invitation emails: share the event link
yourself via WhatsApp, text, or your own email. Real invitation/reminder
email would need a transactional provider (see Phase 2).

## Security notes

- **Row Level Security is the security boundary.** RLS is enabled on every
  table: hosts can touch only their own events/guests/RSVPs; anonymous
  visitors can read only `published` events and insert RSVPs only to
  published events; guest lists and RSVP details are never publicly
  readable. Don't disable RLS or add permissive policies to "fix" an error —
  find the policy that's missing instead.
- **Never ship the `service_role` key** in frontend code, this repo, or
  screenshots. If it ever leaks, rotate it immediately in
  Project Settings → API.
- **Escape user content.** Event titles, descriptions, names, and comments
  are attacker-controlled text; the frontend must HTML-escape everything it
  renders (never inject raw user input via `innerHTML`).
- Public invite links are **unguessable-ish, not secret**: anyone with the
  link can view a published event. Don't put home addresses or gate codes
  in an event you wouldn't share with a stranger who got forwarded the link.
- RSVP spam is possible on any public form. For a personal event the risk
  is low; if it becomes a problem, that's a Phase 2 item (captcha /
  rate limiting).

## Phase 2 (deferred, not in this MVP)

- Real email sending: invitations, confirmations, and reminders via a
  transactional email provider.
- Reminder scheduling (RSVP deadline nudges, day-before reminders).
- Admin view across all events/users.
- Photo uploads to a Supabase Storage bucket (MVP stores a compressed
  photo data URL on the event row, capped at ~1 MB by the schema).
- Multi-host / co-host editing.
- Waitlist when an event hits capacity.
- Check-in mode for the door (mark guests arrived, QR codes).
- Custom domain, captcha on RSVP, calendar (.ics) attachments.

## Files

| File | Purpose |
| --- | --- |
| `index.html` | The entire app (UI + demo mode + Supabase client). |
| `supabase-schema.sql` | Database schema, triggers, and RLS policies. Run once in the Supabase SQL Editor. |
| `SETUP-CHECKLIST.md` | The exact manual steps to launch. |
| `.env.example` | Reference for the two config values (not read by the site). |
| `README.md` | This file. |
