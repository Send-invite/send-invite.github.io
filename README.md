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
  parties, and corporate events — with search and category filters.
- **Invitation studio** with live preview, accent colors, fonts, and an
  optional event photo.
- **Complete event details**: date/time, venue, address with automatic map
  link, virtual meeting link, dress code, RSVP deadline, and contact info.
- **Share anywhere**: WhatsApp, email, copy link, native share sheet, and a
  QR code for print.
- **Public invite page** for guests — countdown timer, directions,
  Add to Google Calendar / downloadable `.ics`, and an RSVP form
  (yes / maybe / no, party size, children, meal preference, dietary notes,
  message to the host). No guest account required.
- **Host dashboard** (sign-in required): only your own events, RSVP totals
  and headcount at a glance, guest list with CSV import/export and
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
| Backend | Supabase free tier — Auth, Postgres, Row Level Security |
| Libraries | `@supabase/supabase-js` (pinned), `qrcodejs` (pinned) via CDN |

## Self-hosting / running your own copy

1. Fork or copy this repo and enable **Settings → Pages → Deploy from a
   branch → `main` / (root)**.
2. Create a free [Supabase](https://supabase.com/dashboard) project.
3. In the Supabase **SQL Editor**, run the full contents of
   [`supabase-schema.sql`](./supabase-schema.sql) once. It creates the
   `profiles`, `events`, `guests`, and `rsvps` tables with indexes,
   constraints, and all Row Level Security policies.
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
6. Push to `main`; GitHub Pages redeploys automatically.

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
| `supabase-schema.sql` | Database schema, constraints, and RLS policies. Run once in the Supabase SQL Editor. |
| `SETUP-CHECKLIST.md` | Owner checklist: what's live and what remains. |
| `.env.example` | Reference for the two config values (not read by the site). |
| `README.md` | This file. |
