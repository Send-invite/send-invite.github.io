# Send Invite — Setup Checklist

Only the steps that need you personally. Check them off top to bottom;
Supabase is the primary backend — demo mode is only a preview fallback until step 4 is done.

## 1. Brand / org

- [x] Brand: **Send Invite** — "Celebrate Every Moment. Invite Everyone."
- [x] GitHub org created: **send-invite**
- [ ] Create the repo **send-invite.github.io** inside that org (public,
      empty — no README) if it doesn't exist yet. That exact repo name is
      what makes the site serve at https://send-invite.github.io/

## 2. Publish on GitHub Pages

- [ ] Push these files to **send-invite/send-invite.github.io**
      (`main` branch, repo root):
      `index.html`, `README.md`, `supabase-schema.sql`,
      `SETUP-CHECKLIST.md`, `.env.example` — or ask Muse to do the push.
- [ ] In the repo, go to **Settings → Pages** → Source: **Deploy from a
      branch** → Branch: **`main`**, folder **`/ (root)`** → **Save**.
- [ ] Wait 1–2 minutes, then open **https://send-invite.github.io/**
      and confirm the page loads.

## 3. Test demo mode

- [ ] On the live site, create a test event, customize it, and publish it.
- [ ] Open the invite link, submit a test RSVP, and confirm it shows in the
      host view. (Remember: demo data is stored only in that browser —
      this just proves the flow works.)

## 4. Connect Supabase (primary backend: real accounts + shared RSVPs)

- [ ] Create a free project at https://supabase.com/dashboard and save the
      database password somewhere safe.
- [ ] Open **SQL Editor → New query**, paste all of `supabase-schema.sql`,
      and click **Run**. Confirm it finishes without errors.
- [ ] Go to **Project Settings → API** and copy the **Project URL** and the
      **anon public key**. (Not the `service_role` key — that one never goes
      in the site or the repo.)
- [ ] Paste both into the `CONFIG` block in `index.html`
      (`SUPABASE_URL`, `SUPABASE_ANON_KEY`), then commit and push — or hand
      the two values to Muse to wire in.
- [ ] In Supabase, go to **Authentication → URL Configuration** and add
      these **Redirect URLs**:
  - [ ] `https://send-invite.github.io/`
  - [ ] `http://localhost:8000/`

## 5. Test the real thing from your phone

- [ ] On the live site, sign up as a host, create an event, and publish it.
- [ ] Copy the invite link and open it on your phone (ideally logged out /
      private window, like a guest would).
- [ ] Submit an RSVP from the phone.
- [ ] Back in the host view, confirm the RSVP arrived with the right party
      size and details.
- [ ] Confirm a **draft** event's link does *not* load for a logged-out
      visitor (only published events are public).

## 6. Later, if you want

- [ ] Custom domain (buy a domain, then Settings → Pages → Custom domain,
      and add the new URL to Supabase Redirect URLs too).
- [ ] Note the free-tier caveat: Supabase free projects pause after about a
      week of inactivity — if invite links stop loading, unpause the
      project in the Supabase dashboard.
