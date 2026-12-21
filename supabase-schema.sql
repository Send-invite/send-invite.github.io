-- Send Invite — Supabase schema (free tier)
-- ============================================================================
-- Run order:
--   1. Create a free Supabase project (https://supabase.com/dashboard).
--   2. Open SQL Editor > New query, paste this whole file, and click Run.
--      It is idempotent where practical (IF NOT EXISTS / DROP POLICY IF
--      EXISTS), so re-running after an edit is generally safe, but review
--      any error before re-running in a project that already has data.
--   3. In Authentication > URL Configuration, add Redirect URLs:
--      https://send-invite.github.io/ and http://localhost:8000/ (local dev).
--   4. Copy Project Settings > API > Project URL and the "anon" public key
--      into the CONFIG block in index.html. The anon key is public-safe
--      ONLY because Row Level Security (below) restricts what it can do.
--      NEVER put the service_role key in index.html or any frontend code —
--      it bypasses RLS entirely.
--
-- Security model:
--   * Hosts (authenticated users) can CRUD only their own events, and the
--     guests/rsvps attached to those events.
--   * Anonymous visitors can SELECT only events with status = 'published'
--     (so public invite links work without login) and INSERT an RSVP only
--     for a published event.
--   * Anonymous visitors CANNOT select guests or rsvps — guest lists,
--     who else is invited, RSVP details, and attendance counts are
--     visible to the host only. A guest sees only the invitation page
--     and their own RSVP form.
--   * Profiles: a user can select/update only their own row.
-- No secrets are contained in this file.
-- ============================================================================

-- gen_random_uuid() lives in pgcrypto; Supabase enables it by default,
-- but this makes the script self-contained.
create extension if not exists pgcrypto;

-- ----------------------------------------------------------------------------
-- Tables
-- ----------------------------------------------------------------------------

create table if not exists public.profiles (
  id           uuid primary key references auth.users (id) on delete cascade,
  display_name text check (char_length(display_name) <= 120),
  created_at   timestamptz not null default now()
);

create table if not exists public.events (
  id            uuid primary key default gen_random_uuid(),
  owner_id      uuid not null references public.profiles (id) on delete cascade,
  -- Note: owner_id references profiles, whose id is the auth.users id, so
  -- auth.uid() = owner_id is the ownership check used by every policy below.
  slug          text not null unique
                check (slug ~ '^[a-z0-9][a-z0-9-]{2,79}$'),
  title         text not null check (char_length(title) between 1 and 200),
  host_name     text,
  category      text,
  event_date    date not null,
  start_time    time,
  end_time      time,
  venue         text,
  address       text,
  maps_url      text check (maps_url is null or maps_url like 'https://%'),
  virtual_url   text check (virtual_url is null or virtual_url like 'https://%'),
  description   text,
  dress_code    text,
  rsvp_deadline date,
  contact       text,
  template_id   text,
  accent_color  text check (accent_color is null or accent_color ~ '^#[0-9a-fA-F]{6}$'),
  font_choice   text check (font_choice is null or font_choice in
                  ('font-serif','font-script','font-modern','font-display')),
  -- Public URL of the uploaded event photo (invite-photos bucket below),
  -- or a compressed data URL fallback if the upload failed. Capped so a
  -- single event cannot bloat the free-tier database / public payload.
  photo_url     text check (photo_url is null or char_length(photo_url) <= 1000000),
  status        text not null default 'draft'
                check (status in ('draft', 'published', 'cancelled')),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

create table if not exists public.guests (
  id         uuid primary key default gen_random_uuid(),
  event_id   uuid not null references public.events (id) on delete cascade,
  name       text not null check (char_length(name) between 1 and 120),
  email      text check (email is null or char_length(email) <= 254),
  phone      text check (phone is null or char_length(phone) <= 40),
  group_name text check (group_name is null or char_length(group_name) <= 80),
  created_at timestamptz not null default now()
);
-- One row per email per event, case-insensitively. Partial index: guests
-- without an email (phone/name only) can still be added freely.
create unique index if not exists guests_event_email_lower_idx
  on public.guests (event_id, lower(email)) where email is not null;

create table if not exists public.rsvps (
  id              uuid primary key default gen_random_uuid(),
  event_id        uuid not null references public.events (id) on delete cascade,
  guest_name      text not null check (char_length(guest_name) between 1 and 120),
  email           text check (email is null or char_length(email) <= 254),
  status          text not null default 'yes'
                  check (status in ('yes', 'no', 'maybe')),
  -- Headcount breakdown. party_size is the total (adults + kids) and is
  -- 0 for a "no" response; adults_count includes the responder.
  party_size      int not null default 1
                  constraint rsvps_party_size_check check (party_size between 0 and 40),
  adults_count    int not null default 1
                  constraint rsvps_adults_count_check check (adults_count between 0 and 20),
  attendee_names  text check (attendee_names is null or char_length(attendee_names) <= 500),
  children_count  int not null default 0
                  constraint rsvps_children_count_check check (children_count between 0 and 20),
  constraint rsvps_counts_consistent check (
    party_size = adults_count + children_count
    and ((status = 'no'  and adults_count = 0 and children_count = 0)
         or (status <> 'no' and adults_count >= 1))
  ),
  meal_preference text check (meal_preference is null or char_length(meal_preference) <= 60),
  dietary         text check (dietary is null or char_length(dietary) <= 300),
  comment         text check (comment is null or char_length(comment) <= 1000),
  created_at      timestamptz not null default now()
);

-- ----------------------------------------------------------------------------
-- Indexes
-- ----------------------------------------------------------------------------

create index if not exists events_slug_idx     on public.events (slug);
create index if not exists events_owner_id_idx on public.events (owner_id);
create index if not exists events_status_idx   on public.events (status);
create index if not exists guests_event_id_idx on public.guests (event_id);
create index if not exists rsvps_event_id_idx  on public.rsvps (event_id);
create index if not exists rsvps_status_idx    on public.rsvps (status);

-- ----------------------------------------------------------------------------
-- updated_at trigger (events)
-- ----------------------------------------------------------------------------

create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists events_set_updated_at on public.events;
create trigger events_set_updated_at
  before update on public.events
  for each row execute function public.set_updated_at();

-- ----------------------------------------------------------------------------
-- Auto-create a profile row when a user signs up
-- ----------------------------------------------------------------------------
-- security definer so the trigger can insert into public.profiles even
-- though the new user has no session yet. search_path is pinned to avoid
-- search-path hijacking, per Supabase guidance.

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, display_name)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'display_name', new.email)
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ----------------------------------------------------------------------------
-- Row Level Security
-- ----------------------------------------------------------------------------

alter table public.profiles enable row level security;
alter table public.events   enable row level security;
alter table public.guests   enable row level security;
alter table public.rsvps    enable row level security;

-- profiles: a user can see and update only their own row.
-- (Inserts happen via the signup trigger above; no insert policy needed.
--  If the frontend ever upserts a profile directly, add an insert policy
--  with check (auth.uid() = id).)
drop policy if exists "profiles_select_own" on public.profiles;
create policy "profiles_select_own"
  on public.profiles for select
  to authenticated
  using (auth.uid() = id);

drop policy if exists "profiles_update_own" on public.profiles;
create policy "profiles_update_own"
  on public.profiles for update
  to authenticated
  using (auth.uid() = id)
  with check (auth.uid() = id);

drop policy if exists "profiles_insert_own" on public.profiles;
create policy "profiles_insert_own"
  on public.profiles for insert
  to authenticated
  with check (auth.uid() = id);

-- events: hosts have full CRUD on their own events.
drop policy if exists "events_host_select" on public.events;
create policy "events_host_select"
  on public.events for select
  to authenticated
  using (auth.uid() = owner_id);

drop policy if exists "events_host_insert" on public.events;
create policy "events_host_insert"
  on public.events for insert
  to authenticated
  with check (auth.uid() = owner_id);

drop policy if exists "events_host_update" on public.events;
create policy "events_host_update"
  on public.events for update
  to authenticated
  using (auth.uid() = owner_id)
  with check (auth.uid() = owner_id);

drop policy if exists "events_host_delete" on public.events;
create policy "events_host_delete"
  on public.events for delete
  to authenticated
  using (auth.uid() = owner_id);

-- events: anyone (including logged-out guests opening an invite link)
-- can read published events, plus cancelled ones so guests see a
-- cancellation notice instead of a dead link. Drafts stay private.
drop policy if exists "events_anon_select_published" on public.events;
create policy "events_anon_select_published"
  on public.events for select
  to anon, authenticated
  using (status in ('published', 'cancelled'));

-- guests: host-only, via ownership of the parent event.
-- Deliberately NO anon policy: guest lists are never publicly readable.
drop policy if exists "guests_host_all" on public.guests;
create policy "guests_host_all"
  on public.guests for all
  to authenticated
  using (
    exists (
      select 1 from public.events e
      where e.id = guests.event_id
        and e.owner_id = auth.uid()
    )
  )
  with check (
    exists (
      select 1 from public.events e
      where e.id = guests.event_id
        and e.owner_id = auth.uid()
    )
  );

-- rsvps: host can read/manage RSVPs for their own events.
-- Deliberately NO anon SELECT: RSVP details are host-only.
drop policy if exists "rsvps_host_all" on public.rsvps;
create policy "rsvps_host_all"
  on public.rsvps for all
  to authenticated
  using (
    exists (
      select 1 from public.events e
      where e.id = rsvps.event_id
        and e.owner_id = auth.uid()
    )
  )
  with check (
    exists (
      select 1 from public.events e
      where e.id = rsvps.event_id
        and e.owner_id = auth.uid()
    )
  );

-- rsvps: anyone can submit an RSVP, but only to a published event.
-- (Also granted to authenticated so a logged-in guest can RSVP to
--  someone else's event; the host policy above covers their own events.)
drop policy if exists "rsvps_anon_insert_published" on public.rsvps;
create policy "rsvps_anon_insert_published"
  on public.rsvps for insert
  to anon, authenticated
  with check (
    exists (
      select 1 from public.events e
      where e.id = rsvps.event_id
        and e.status = 'published'
        and e.event_date >= current_date
        and (e.rsvp_deadline is null or e.rsvp_deadline >= current_date)
    )
  );

-- ----------------------------------------------------------------------------
-- Table privileges (RLS above still decides which ROWS each role can touch;
-- these grants only decide which operations are attempted at all).
-- ----------------------------------------------------------------------------
grant select on public.events to anon, authenticated;
grant insert on public.rsvps to anon, authenticated;
grant select, insert, update, delete
  on public.profiles, public.events, public.guests, public.rsvps
  to authenticated;
-- No grants to anon on profiles/guests, and no anon select on rsvps:
-- guest lists and RSVP details are never publicly readable.


-- ----------------------------------------------------------------------------
-- Event photo storage (thumbnails + shared-link previews)
-- ----------------------------------------------------------------------------
-- Public bucket: the photo is the Open Graph preview image for shared
-- links, so crawlers/guests must read it unauthenticated. Writes are
-- owner-scoped to invite-photos/<auth.uid()>/... — see
-- migrations/2026-12-21-invite-photos.sql for the standalone migration.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'invite-photos',
  'invite-photos',
  true,
  5242880, -- 5 MB (app compresses to ~1200x630 JPEG, far below this)
  array['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- Public read (link-preview crawlers + guests' browsers).
drop policy if exists "invite_photos_public_read" on storage.objects;
create policy "invite_photos_public_read"
  on storage.objects for select
  to anon, authenticated
  using (bucket_id = 'invite-photos');

-- Hosts write only inside their own folder: <auth.uid()>/...
drop policy if exists "invite_photos_owner_insert" on storage.objects;
create policy "invite_photos_owner_insert"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'invite-photos'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists "invite_photos_owner_update" on storage.objects;
create policy "invite_photos_owner_update"
  on storage.objects for update
  to authenticated
  using (
    bucket_id = 'invite-photos'
    and (storage.foldername(name))[1] = auth.uid()::text
  )
  with check (
    bucket_id = 'invite-photos'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

drop policy if exists "invite_photos_owner_delete" on storage.objects;
create policy "invite_photos_owner_delete"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'invite-photos'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

-- Sanity check afterwards:
--   select id, public, file_size_limit from storage.buckets
--    where id = 'invite-photos';
--   select policyname, cmd, roles from pg_policies
--    where schemaname = 'storage' and tablename = 'objects'
--      and policyname like 'invite_photos%';

-- Send Invite — design preview stock photos bucket
-- ============================================================================
-- Run once in the Supabase SQL Editor (idempotent; safe to re-run).
--
-- Creates a PUBLIC storage bucket "design-photos" holding the downloaded
-- stock photos used in design previews (tpl1.jpg … tpl33.jpg, see
-- design-photos/MANIFEST.md for provenance). Photos are served from our
-- own storage — the site never hotlinks external image hosts.
--
-- Public SELECT only. There are deliberately NO insert/update/delete
-- policies for anon or authenticated users: only the project owner
-- (dashboard / service role) uploads or replaces design photos.
-- ============================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'design-photos',
  'design-photos',
  true,
  2097152, -- 2 MB (app photos are 800x500 JPEGs, well below this)
  array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- Public read (design previews + link-preview crawlers).
drop policy if exists "design_photos_public_read" on storage.objects;
create policy "design_photos_public_read"
  on storage.objects for select
  to anon, authenticated
  using (bucket_id = 'design-photos');

-- No write policies: uploads happen only via dashboard / service role.


-- ============================================================================
-- Done. Quick sanity checks you can run in the SQL Editor afterwards:
--   select tablename, rowsecurity from pg_tables where schemaname = 'public';
--   select policyname, tablename, cmd, roles from pg_policies
--    where schemaname = 'public' order by tablename, policyname;
-- ============================================================================
