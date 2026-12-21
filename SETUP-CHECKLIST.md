# Send Invite — Owner Checklist

Status of the production site at **https://send-invite.github.io/** and the
few things that still need the owner personally.

## Done

- [x] Brand: **Send Invite** — "Celebrate Every Moment. Invite Everyone."
- [x] GitHub org **send-invite** with repo **send-invite.github.io**
      (public), GitHub Pages enabled (main / root, HTTPS enforced) —
      site live at https://send-invite.github.io/
- [x] Supabase free project **send-invite** created; database schema and
      Row Level Security policies installed (`supabase-schema.sql`)
- [x] Auth Site URL and Redirect URLs set to https://send-invite.github.io/
      (plus http://localhost:8000/ for local development)
- [x] Backend URL + anon key wired into `index.html` and deployed;
      anonymous access verified (published invites readable by link;
      guest lists, RSVPs, and profiles blocked)
- [x] Production cleanup: no demo/sample content; events are visible only
      after sign-in, and each host sees only their own events

## Remaining owner tasks

- [ ] Deploy the `delete-account` Edge Function (`supabase functions deploy delete-account`, **Verify JWT ON** — opposite of `invite`); no extra secrets needed. Then test My Events → Delete account with a throwaway account.
- [ ] **End-to-end test as a customer**: sign up on the live site, create
      and publish an invitation, open the share link on your phone while
      logged out (like a guest), submit an RSVP, and confirm it appears in
      your dashboard with the right party size.
- [ ] Confirm a **draft** invitation's link does *not* load for a
      logged-out visitor, and that My Events redirects to sign-in when
      logged out.
- [ ] Keep the Supabase database password somewhere safe (password
      manager). It is not needed by the site, but Supabase may ask for it
      for project administration.
- [ ] Decide on a support/contact channel before promoting the site
      publicly — the Privacy Policy and Terms currently say "contact us
      through the site"; add a real contact email there when one exists.

## Ongoing / optional

- [ ] Free Supabase projects pause after inactivity — if invite links stop
      loading, unpause the project in the Supabase dashboard. Regular use
      keeps it awake.
- [ ] Export guest lists / RSVPs (CSV) for important events — the free
      tier has no automatic backups.
- [ ] Custom domain (optional): buy a domain, set it under repo
      **Settings → Pages → Custom domain**, then add the new URL to
      Supabase **Authentication → URL Configuration** redirect URLs and
      update the canonical/OG URLs in `index.html`.
- [ ] Future enhancements if wanted: invitation/reminder email via a
      transactional provider, Google sign-in, custom RSVP questions,
      photo gallery, admin view. None are required for customers today.
