-- Send Invite — schema reconciliation migration (2026-12-21)
-- ============================================================================
-- WHY: the live project was initialised from an earlier schema version
-- (rsvps had guests_count / attending instead of party_size / status /
-- children_count), while the app + supabase-schema.sql have moved on.
-- Running migrations/2026-12-21-adults-count.sql therefore failed with
-- ERROR 42703 (column "party_size" does not exist).
--
-- WHAT THIS DOES: brings ANY prior version of the four app tables
-- (profiles / events / guests / rsvps) up to the current schema in
-- supabase-schema.sql, in one idempotent, defensive pass:
--   * creates tables/columns that are missing (current types/defaults);
--   * backfills new columns from plausible old column names (see mapping
--     below), only where the new column is still empty;
--   * normalises status values and RSVP counts (incl. adults_count and
--     party_size 0..40 from the adults-count migration — running this
--     file makes that file unnecessary);
--   * re-adds current CHECK constraints as NOT VALID and validates them
--     only when existing rows already comply (otherwise leaves them
--     NOT VALID with a NOTICE — they still apply to new/updated rows);
--   * unique slug + unique guest-email-per-event indexes, guarded so
--     duplicates cannot abort the migration;
--   * enables RLS and drop-and-recreates ALL current policies + grants
--     (anon: SELECT published/cancelled events, INSERT rsvps only;
--      authenticated: own-data CRUD; no anon guests/rsvps-select/profiles);
--   * updated_at + signup-profile triggers, indexes;
--   * storage buckets invite-photos + design-photos and their policies
--     (already live; re-asserted idempotently).
--
-- SAFETY: no table/column/row is dropped or deleted. Old columns are
-- left in place (their NOT NULL is relaxed so app inserts that don't
-- know about them cannot fail). Existing accounts/events/RSVPs are
-- preserved; backfills only fill empty new columns.
--
-- OLD -> NEW COLUMN MAPPING (applied only if the old column exists):
--   profiles.display_name <- name | full_name | username | email
--   events.owner_id       <- user_id | owner | created_by | host_id
--   events.slug           <- invite_slug | code | short_code
--                            (else generated from title + id)
--   events.title          <- name | event_name | event_title
--   events.host_name      <- host | hostname | organizer
--   events.category       <- type | event_type
--   events.event_date     <- date | event_day | start_date
--   events.start_time     <- start | time | event_time
--   events.end_time       <- end
--   events.venue          <- location | venue_name | place
--   events.address        <- venue_address | location_address
--   events.maps_url       <- map_url | maps_link | google_maps_url
--   events.virtual_url    <- meeting_url | virtual_link | zoom_url
--   events.description    <- details | desc | about | message
--   events.dress_code     <- dresscode | dress
--   events.rsvp_deadline  <- deadline | rsvp_by
--   events.contact        <- contact_info | phone | email
--   events.template_id    <- template | design | theme
--   events.accent_color   <- accent | color | theme_color
--   events.font_choice    <- font
--   events.photo_url      <- photo | image_url | image | cover_url
--                            | thumbnail
--   events.status         <- state | published/is_published (boolean)
--                            values normalised: live/active/public ->
--                            published, canceled -> cancelled, else draft
--   guests.event_id       <- invite_id
--   guests.name           <- guest_name | full_name
--   guests.phone          <- phone_number | mobile
--   guests.group_name     <- "group" | groupname | party
--   rsvps.event_id        <- invite_id
--   rsvps.guest_name      <- name | full_name | respondent
--   rsvps.email           <- guest_email
--   rsvps.status          <- attending | response | rsvp_status |
--                            answer | attending_status
--                            true/yes/attending/accepted/coming -> yes
--                            false/no/declined/not attending    -> no
--                            maybe/tentative                     -> maybe
--   rsvps.party_size      <- guests_count | guest_count | party |
--                            total_count | attendees | count | headcount
--   rsvps.adults_count    <- adults | adult_count
--                            (else derived: party_size - children_count)
--   rsvps.children_count  <- kids | kids_count | children | child_count
--   rsvps.attendee_names  <- names | attendees | party_names
--   rsvps.meal_preference <- meal | food_preference
--   rsvps.dietary         <- dietary_restrictions | diet
--   rsvps.comment         <- note | notes | message | comments
--   *.created_at          <- inserted_at (rsvps also responded_at)
--
-- HOW TO RUN: Supabase Dashboard -> SQL Editor -> New query -> paste this
-- whole file -> Run. Safe to re-run. Watch the NOTICE output at the end
-- (final rsvps column list + any constraint that could not validate).
-- ============================================================================

create extension if not exists pgcrypto;

-- ----------------------------------------------------------------------------
-- 0. Helpers (session-local; dropped with the SQL Editor session)
-- ----------------------------------------------------------------------------

create or replace function pg_temp.si_has_col(p_table text, p_col text)
returns boolean language sql stable as $$
  select exists (
    select 1 from information_schema.columns
     where table_schema = 'public' and table_name = p_table
       and column_name = p_col
  );
$$;

-- Backfill target from a same-meaning old text-ish column, only into
-- rows where target is still null. No-op if either column is absent.
create or replace function pg_temp.si_backfill_text(
  p_table text, p_target text, p_source text)
returns void language plpgsql as $$
begin
  if p_target <> p_source
     and pg_temp.si_has_col(p_table, p_target)
     and pg_temp.si_has_col(p_table, p_source) then
    execute format(
      'update public.%I set %I = %I::text
        where %I is null and %I is not null and btrim(%I::text) <> ''''',
      p_table, p_target, p_source, p_target, p_source, p_source);
  end if;
end;
$$;

create or replace function pg_temp.si_backfill_int(
  p_table text, p_target text, p_source text)
returns void language plpgsql as $$
begin
  if p_target <> p_source
     and pg_temp.si_has_col(p_table, p_target)
     and pg_temp.si_has_col(p_table, p_source) then
    execute format(
      'update public.%I set %I = btrim(%I::text)::int
        where %I is null and %I is not null
          and btrim(%I::text) ~ ''^-?[0-9]+$''',
      p_table, p_target, p_source, p_target, p_source, p_source);
  end if;
end;
$$;

create or replace function pg_temp.si_backfill_uuid(
  p_table text, p_target text, p_source text)
returns void language plpgsql as $$
begin
  if p_target <> p_source
     and pg_temp.si_has_col(p_table, p_target)
     and pg_temp.si_has_col(p_table, p_source) then
    execute format(
      'update public.%I set %I = btrim(%I::text)::uuid
        where %I is null and %I is not null
          and btrim(%I::text) ~
            ''^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$''',
      p_table, p_target, p_source, p_target, p_source, p_source);
  end if;
exception when others then
  raise notice 'backfill %.% from % skipped: %', p_table, p_target, p_source, sqlerrm;
end;
$$;

create or replace function pg_temp.si_backfill_date(
  p_table text, p_target text, p_source text)
returns void language plpgsql as $$
begin
  if p_target <> p_source
     and pg_temp.si_has_col(p_table, p_target)
     and pg_temp.si_has_col(p_table, p_source) then
    execute format(
      'update public.%I set %I = left(btrim(%I::text), 10)::date
        where %I is null and %I is not null
          and btrim(%I::text) ~ ''^[0-9]{4}-[0-9]{2}-[0-9]{2}''',
      p_table, p_target, p_source, p_target, p_source, p_source);
  end if;
exception when others then
  raise notice 'backfill %.% from % skipped: %', p_table, p_target, p_source, sqlerrm;
end;
$$;

create or replace function pg_temp.si_backfill_time(
  p_table text, p_target text, p_source text)
returns void language plpgsql as $$
begin
  if p_target <> p_source
     and pg_temp.si_has_col(p_table, p_target)
     and pg_temp.si_has_col(p_table, p_source) then
    execute format(
      'update public.%I set %I = left(btrim(%I::text), 8)::time
        where %I is null and %I is not null
          and btrim(%I::text) ~ ''^[0-9]{1,2}:[0-9]{2}''',
      p_table, p_target, p_source, p_target, p_source, p_source);
  end if;
exception when others then
  raise notice 'backfill %.% from % skipped: %', p_table, p_target, p_source, sqlerrm;
end;
$$;

-- RSVP status from an old attending/response column (boolean or text).
create or replace function pg_temp.si_backfill_rsvp_status(p_source text)
returns void language plpgsql as $$
begin
  if pg_temp.si_has_col('rsvps', 'status')
     and pg_temp.si_has_col('rsvps', p_source) then
    execute format(
      'update public.rsvps set status = case
         when lower(btrim(%I::text)) in
              (''true'',''t'',''yes'',''y'',''1'',''attending'',''accepted'',
               ''coming'',''confirmed'',''going'') then ''yes''
         when lower(btrim(%I::text)) in
              (''false'',''f'',''no'',''n'',''0'',''declined'',
               ''not attending'',''not_attending'',''cant'')
              then ''no''
         when lower(btrim(%I::text)) in
              (''maybe'',''tentative'',''unsure'') then ''maybe''
         else null end
       where status is null and %I is not null',
      p_source, p_source, p_source, p_source);
  end if;
end;
$$;

-- Event status from an old published/is_published boolean-ish column.
create or replace function pg_temp.si_backfill_published(p_source text)
returns void language plpgsql as $$
begin
  if pg_temp.si_has_col('events', 'status')
     and pg_temp.si_has_col('events', p_source) then
    execute format(
      'update public.events set status = case
         when lower(btrim(%I::text)) in (''true'',''t'',''yes'',''1'')
              then ''published''
         when lower(btrim(%I::text)) in (''false'',''f'',''no'',''0'')
              then ''draft''
         else null end
       where status is null and %I is not null',
      p_source, p_source, p_source);
  end if;
end;
$$;

-- Add a CHECK constraint NOT VALID (applies to new/updated rows at once),
-- then validate it only if existing rows already comply.
create or replace function pg_temp.si_add_check(
  p_table text, p_name text, p_expr text)
returns void language plpgsql as $$
begin
  if not exists (
    select 1 from pg_constraint
     where conname = p_name
       and conrelid = ('public.' || p_table)::regclass
  ) then
    execute format('alter table public.%I add constraint %I check (%s) not valid',
                   p_table, p_name, p_expr);
  end if;
  begin
    execute format('alter table public.%I validate constraint %I',
                   p_table, p_name);
  exception when others then
    raise notice 'constraint % on % left NOT VALID (existing rows): %',
      p_name, p_table, sqlerrm;
  end;
end;
$$;

-- ----------------------------------------------------------------------------
-- 1. Create any missing tables with the current definitions
-- ----------------------------------------------------------------------------

create table if not exists public.profiles (
  id           uuid primary key references auth.users (id) on delete cascade,
  display_name text check (char_length(display_name) <= 120),
  created_at   timestamptz not null default now()
);

create table if not exists public.events (
  id            uuid primary key default gen_random_uuid(),
  owner_id      uuid not null references public.profiles (id) on delete cascade,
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

create table if not exists public.rsvps (
  id              uuid primary key default gen_random_uuid(),
  event_id        uuid not null references public.events (id) on delete cascade,
  guest_name      text not null check (char_length(guest_name) between 1 and 120),
  email           text check (email is null or char_length(email) <= 254),
  status          text not null default 'yes'
                  check (status in ('yes', 'no', 'maybe')),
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
-- 2. Drop CHECK constraints on the four tables (old versions may block the
--    backfills/normalisation below; current checks are re-added in step 7).
--    Primary keys, uniques and foreign keys are untouched.
-- ----------------------------------------------------------------------------

do $$
declare r record;
begin
  for r in
    select conrelid::regclass::text as tbl, conname
      from pg_constraint
     where contype = 'c'
       and conrelid in ('public.profiles'::regclass, 'public.events'::regclass,
                        'public.guests'::regclass,   'public.rsvps'::regclass)
  loop
    execute format('alter table %s drop constraint %I', r.tbl, r.conname);
  end loop;
end;
$$;

-- ----------------------------------------------------------------------------
-- 3. Add every missing current column. Status/count/timestamp columns are
--    added WITHOUT defaults first so backfills can tell old rows apart;
--    defaults + NOT NULL are applied in step 6.
-- ----------------------------------------------------------------------------

alter table public.profiles add column if not exists display_name text;
alter table public.profiles add column if not exists created_at   timestamptz;

alter table public.events add column if not exists owner_id      uuid;
alter table public.events add column if not exists slug          text;
alter table public.events add column if not exists title         text;
alter table public.events add column if not exists host_name     text;
alter table public.events add column if not exists category      text;
alter table public.events add column if not exists event_date    date;
alter table public.events add column if not exists start_time    time;
alter table public.events add column if not exists end_time      time;
alter table public.events add column if not exists venue         text;
alter table public.events add column if not exists address       text;
alter table public.events add column if not exists maps_url      text;
alter table public.events add column if not exists virtual_url   text;
alter table public.events add column if not exists description   text;
alter table public.events add column if not exists dress_code    text;
alter table public.events add column if not exists rsvp_deadline date;
alter table public.events add column if not exists contact       text;
alter table public.events add column if not exists template_id   text;
alter table public.events add column if not exists accent_color  text;
alter table public.events add column if not exists font_choice   text;
alter table public.events add column if not exists photo_url     text;
alter table public.events add column if not exists status        text;
alter table public.events add column if not exists created_at    timestamptz;
alter table public.events add column if not exists updated_at    timestamptz;

alter table public.guests add column if not exists event_id   uuid;
alter table public.guests add column if not exists name       text;
alter table public.guests add column if not exists email      text;
alter table public.guests add column if not exists phone      text;
alter table public.guests add column if not exists group_name text;
alter table public.guests add column if not exists created_at timestamptz;

alter table public.rsvps add column if not exists event_id        uuid;
alter table public.rsvps add column if not exists guest_name      text;
alter table public.rsvps add column if not exists email           text;
alter table public.rsvps add column if not exists status          text;
alter table public.rsvps add column if not exists party_size      int;
alter table public.rsvps add column if not exists adults_count    int;
alter table public.rsvps add column if not exists attendee_names  text;
alter table public.rsvps add column if not exists children_count  int;
alter table public.rsvps add column if not exists meal_preference text;
alter table public.rsvps add column if not exists dietary         text;
alter table public.rsvps add column if not exists comment         text;
alter table public.rsvps add column if not exists created_at      timestamptz;

-- Relax NOT NULL on leftover old columns so app inserts (which don't set
-- them) cannot fail. Old columns themselves are kept, with their data.
do $$
declare r record;
begin
  for r in
    select table_name, column_name
      from information_schema.columns
     where table_schema = 'public'
       and table_name in ('profiles', 'events', 'guests', 'rsvps')
       and is_nullable = 'NO'
       and column_name not in (
         'id','display_name','created_at','owner_id','slug','title',
         'host_name','category','event_date','start_time','end_time',
         'venue','address','maps_url','virtual_url','description',
         'dress_code','rsvp_deadline','contact','template_id',
         'accent_color','font_choice','photo_url','status','updated_at',
         'event_id','name','email','phone','group_name','guest_name',
         'party_size','adults_count','attendee_names','children_count',
         'meal_preference','dietary','comment')
  loop
    execute format('alter table public.%I alter column %I drop not null',
                   r.table_name, r.column_name);
  end loop;
end;
$$;

-- ----------------------------------------------------------------------------
-- 4. Backfill new columns from old ones (mapping in the header)
-- ----------------------------------------------------------------------------

-- profiles
select pg_temp.si_backfill_text('profiles', 'display_name', 'name');
select pg_temp.si_backfill_text('profiles', 'display_name', 'full_name');
select pg_temp.si_backfill_text('profiles', 'display_name', 'username');
select pg_temp.si_backfill_text('profiles', 'display_name', 'email');

-- Make sure every auth user has a profile row (Manoj's account included),
-- so events.owner_id has something valid to point at.
insert into public.profiles (id, display_name)
select u.id,
       coalesce(u.raw_user_meta_data ->> 'display_name', u.email)
  from auth.users u
 where not exists (
   select 1 from public.profiles p where p.id::text = u.id::text
 );

-- events
select pg_temp.si_backfill_uuid('events', 'owner_id', 'user_id');
select pg_temp.si_backfill_uuid('events', 'owner_id', 'owner');
select pg_temp.si_backfill_uuid('events', 'owner_id', 'created_by');
select pg_temp.si_backfill_uuid('events', 'owner_id', 'host_id');
select pg_temp.si_backfill_text('events', 'slug', 'invite_slug');
select pg_temp.si_backfill_text('events', 'slug', 'code');
select pg_temp.si_backfill_text('events', 'slug', 'short_code');
select pg_temp.si_backfill_text('events', 'title', 'name');
select pg_temp.si_backfill_text('events', 'title', 'event_name');
select pg_temp.si_backfill_text('events', 'title', 'event_title');
select pg_temp.si_backfill_text('events', 'host_name', 'host');
select pg_temp.si_backfill_text('events', 'host_name', 'hostname');
select pg_temp.si_backfill_text('events', 'host_name', 'organizer');
select pg_temp.si_backfill_text('events', 'category', 'type');
select pg_temp.si_backfill_text('events', 'category', 'event_type');
select pg_temp.si_backfill_date('events', 'event_date', 'date');
select pg_temp.si_backfill_date('events', 'event_date', 'event_day');
select pg_temp.si_backfill_date('events', 'event_date', 'start_date');
select pg_temp.si_backfill_time('events', 'start_time', 'start');
select pg_temp.si_backfill_time('events', 'start_time', 'time');
select pg_temp.si_backfill_time('events', 'start_time', 'event_time');
select pg_temp.si_backfill_time('events', 'end_time', 'end');
select pg_temp.si_backfill_text('events', 'venue', 'location');
select pg_temp.si_backfill_text('events', 'venue', 'venue_name');
select pg_temp.si_backfill_text('events', 'venue', 'place');
select pg_temp.si_backfill_text('events', 'address', 'venue_address');
select pg_temp.si_backfill_text('events', 'address', 'location_address');
select pg_temp.si_backfill_text('events', 'maps_url', 'map_url');
select pg_temp.si_backfill_text('events', 'maps_url', 'maps_link');
select pg_temp.si_backfill_text('events', 'maps_url', 'google_maps_url');
select pg_temp.si_backfill_text('events', 'virtual_url', 'meeting_url');
select pg_temp.si_backfill_text('events', 'virtual_url', 'virtual_link');
select pg_temp.si_backfill_text('events', 'virtual_url', 'zoom_url');
select pg_temp.si_backfill_text('events', 'description', 'details');
select pg_temp.si_backfill_text('events', 'description', 'desc');
select pg_temp.si_backfill_text('events', 'description', 'about');
select pg_temp.si_backfill_text('events', 'description', 'message');
select pg_temp.si_backfill_text('events', 'dress_code', 'dresscode');
select pg_temp.si_backfill_text('events', 'dress_code', 'dress');
select pg_temp.si_backfill_date('events', 'rsvp_deadline', 'deadline');
select pg_temp.si_backfill_date('events', 'rsvp_deadline', 'rsvp_by');
select pg_temp.si_backfill_text('events', 'contact', 'contact_info');
select pg_temp.si_backfill_text('events', 'contact', 'phone');
select pg_temp.si_backfill_text('events', 'contact', 'email');
select pg_temp.si_backfill_text('events', 'template_id', 'template');
select pg_temp.si_backfill_text('events', 'template_id', 'design');
select pg_temp.si_backfill_text('events', 'template_id', 'theme');
select pg_temp.si_backfill_text('events', 'accent_color', 'accent');
select pg_temp.si_backfill_text('events', 'accent_color', 'color');
select pg_temp.si_backfill_text('events', 'accent_color', 'theme_color');
select pg_temp.si_backfill_text('events', 'font_choice', 'font');
select pg_temp.si_backfill_text('events', 'photo_url', 'photo');
select pg_temp.si_backfill_text('events', 'photo_url', 'image_url');
select pg_temp.si_backfill_text('events', 'photo_url', 'image');
select pg_temp.si_backfill_text('events', 'photo_url', 'cover_url');
select pg_temp.si_backfill_text('events', 'photo_url', 'thumbnail');
select pg_temp.si_backfill_text('events', 'status', 'state');
select pg_temp.si_backfill_published('is_published');
select pg_temp.si_backfill_published('published');

-- guests
select pg_temp.si_backfill_uuid('guests', 'event_id', 'invite_id');
select pg_temp.si_backfill_text('guests', 'name', 'guest_name');
select pg_temp.si_backfill_text('guests', 'name', 'full_name');
select pg_temp.si_backfill_text('guests', 'phone', 'phone_number');
select pg_temp.si_backfill_text('guests', 'phone', 'mobile');
select pg_temp.si_backfill_text('guests', 'group_name', 'group');
select pg_temp.si_backfill_text('guests', 'group_name', 'groupname');
select pg_temp.si_backfill_text('guests', 'group_name', 'party');

-- rsvps
select pg_temp.si_backfill_uuid('rsvps', 'event_id', 'invite_id');
select pg_temp.si_backfill_text('rsvps', 'guest_name', 'name');
select pg_temp.si_backfill_text('rsvps', 'guest_name', 'full_name');
select pg_temp.si_backfill_text('rsvps', 'guest_name', 'respondent');
select pg_temp.si_backfill_text('rsvps', 'email', 'guest_email');
select pg_temp.si_backfill_rsvp_status('attending');
select pg_temp.si_backfill_rsvp_status('response');
select pg_temp.si_backfill_rsvp_status('rsvp_status');
select pg_temp.si_backfill_rsvp_status('answer');
select pg_temp.si_backfill_rsvp_status('attending_status');
select pg_temp.si_backfill_int('rsvps', 'party_size', 'guests_count');
select pg_temp.si_backfill_int('rsvps', 'party_size', 'guest_count');
select pg_temp.si_backfill_int('rsvps', 'party_size', 'party');
select pg_temp.si_backfill_int('rsvps', 'party_size', 'total_count');
select pg_temp.si_backfill_int('rsvps', 'party_size', 'attendees');
select pg_temp.si_backfill_int('rsvps', 'party_size', 'count');
select pg_temp.si_backfill_int('rsvps', 'party_size', 'headcount');
select pg_temp.si_backfill_int('rsvps', 'adults_count', 'adults');
select pg_temp.si_backfill_int('rsvps', 'adults_count', 'adult_count');
select pg_temp.si_backfill_int('rsvps', 'children_count', 'kids');
select pg_temp.si_backfill_int('rsvps', 'children_count', 'kids_count');
select pg_temp.si_backfill_int('rsvps', 'children_count', 'children');
select pg_temp.si_backfill_int('rsvps', 'children_count', 'child_count');
select pg_temp.si_backfill_text('rsvps', 'attendee_names', 'names');
select pg_temp.si_backfill_text('rsvps', 'attendee_names', 'attendees');
select pg_temp.si_backfill_text('rsvps', 'attendee_names', 'party_names');
select pg_temp.si_backfill_text('rsvps', 'meal_preference', 'meal');
select pg_temp.si_backfill_text('rsvps', 'meal_preference', 'food_preference');
select pg_temp.si_backfill_text('rsvps', 'dietary', 'dietary_restrictions');
select pg_temp.si_backfill_text('rsvps', 'dietary', 'diet');
select pg_temp.si_backfill_text('rsvps', 'comment', 'note');
select pg_temp.si_backfill_text('rsvps', 'comment', 'notes');
select pg_temp.si_backfill_text('rsvps', 'comment', 'message');
select pg_temp.si_backfill_text('rsvps', 'comment', 'comments');

-- created_at from old timestamp names (only where still empty)
do $$
declare t text;
begin
  foreach t in array array['profiles','events','guests','rsvps'] loop
    if pg_temp.si_has_col(t, 'inserted_at') then
      execute format(
        'update public.%I set created_at = inserted_at
          where created_at is null and inserted_at is not null', t);
    end if;
  end loop;
  if pg_temp.si_has_col('rsvps', 'responded_at') then
    update public.rsvps set created_at = responded_at
     where created_at is null and responded_at is not null;
  end if;
end;
$$;

-- ----------------------------------------------------------------------------
-- 5. Normalise values so current constraints/app assumptions hold
-- ----------------------------------------------------------------------------

-- Events: status vocabulary, required fields, slug shape + uniqueness.
update public.events set status = case lower(btrim(coalesce(status, '')))
    when 'published' then 'published'
    when 'live'      then 'published'
    when 'active'    then 'published'
    when 'public'    then 'published'
    when 'cancelled' then 'cancelled'
    when 'canceled'  then 'cancelled'
    else 'draft'
  end;

update public.events set title = 'Untitled invitation'
 where title is null or btrim(title) = '';
update public.events set event_date = current_date where event_date is null;

-- Ownerless events (old schema had no owner): attach to the earliest
-- profile so the host can see/manage them after sign-in.
update public.events
   set owner_id = (select id from public.profiles
                    order by created_at nulls last, id limit 1)
 where owner_id is null
   and exists (select 1 from public.profiles);

-- Generate a slug where missing, slugify where malformed, de-duplicate.
update public.events
   set slug = trim(both '-' from
         regexp_replace(lower(title), '[^a-z0-9]+', '-', 'g'))
         || '-' || substr(id::text, 1, 8)
 where slug is null or btrim(slug) = '';

update public.events
   set slug = left(trim(both '-' from
         regexp_replace(lower(slug), '[^a-z0-9]+', '-', 'g')), 80)
 where slug !~ '^[a-z0-9][a-z0-9-]{2,79}$';

update public.events
   set slug = left(slug, 71) || '-' || substr(id::text, 1, 8)
 where char_length(slug) < 3;

update public.events e
   set slug = left(e.slug, 71) || '-' || substr(e.id::text, 1, 8)
 where e.id in (
   select id from (
     select id, row_number() over (
              partition by slug order by created_at nulls last, id) as rn
       from public.events
   ) ranked where rn > 1
 );

-- Only https links survive in URL fields (current CHECKs require it).
update public.events set maps_url = null
 where maps_url is not null and maps_url not like 'https://%';
update public.events set virtual_url = null
 where virtual_url is not null and virtual_url not like 'https://%';
update public.events set accent_color = null
 where accent_color is not null
   and accent_color !~ '^#[0-9a-fA-F]{6}$';
update public.events set font_choice = null
 where font_choice is not null
   and font_choice not in ('font-serif','font-script','font-modern','font-display');

-- Guests / RSVPs: required names.
update public.guests set name = coalesce(nullif(btrim(email), ''), 'Guest')
 where name is null or btrim(name) = '';
update public.rsvps set guest_name = coalesce(nullif(btrim(email), ''), 'Guest')
 where guest_name is null or btrim(guest_name) = '';

-- RSVPs: status vocabulary + adult/kid/total reconciliation.
-- Old semantics (guests_count): total party including the responder,
-- kids asked separately, so adults = greatest(party - kids, 1).
update public.rsvps set status = case lower(btrim(coalesce(status, '')))
    when 'yes'   then 'yes'
    when 'no'    then 'no'
    when 'maybe' then 'maybe'
    else 'yes'
  end;

update public.rsvps
   set children_count = least(greatest(coalesce(children_count, 0), 0), 20);

update public.rsvps
   set adults_count = case
         when adults_count is not null
           then least(greatest(adults_count, 1), 20)
         when party_size is not null
           then least(greatest(party_size - children_count, 1), 20)
         else 1
       end
 where status <> 'no';

update public.rsvps
   set adults_count = 0, children_count = 0, party_size = 0
 where status = 'no';

update public.rsvps
   set party_size = adults_count + children_count
 where status <> 'no';

-- Timestamps.
update public.profiles set created_at = now() where created_at is null;
update public.events   set created_at = now() where created_at is null;
update public.events   set updated_at = coalesce(updated_at, created_at, now());
update public.guests   set created_at = now() where created_at is null;
update public.rsvps    set created_at = now() where created_at is null;

-- ----------------------------------------------------------------------------
-- 6. Defaults + NOT NULL (NOT NULL only where no nulls remain)
-- ----------------------------------------------------------------------------

alter table public.profiles alter column created_at   set default now();
alter table public.events   alter column status       set default 'draft';
alter table public.events   alter column created_at   set default now();
alter table public.events   alter column updated_at   set default now();
alter table public.guests   alter column created_at   set default now();
alter table public.rsvps    alter column status       set default 'yes';
alter table public.rsvps    alter column party_size   set default 1;
alter table public.rsvps    alter column adults_count set default 1;
alter table public.rsvps    alter column children_count set default 0;
alter table public.rsvps    alter column created_at   set default now();

do $$
declare r record; n bigint;
begin
  for r in
    select * from (values
      ('profiles','created_at'),
      ('events','owner_id'), ('events','slug'), ('events','title'),
      ('events','event_date'), ('events','status'),
      ('events','created_at'), ('events','updated_at'),
      ('guests','event_id'), ('guests','name'), ('guests','created_at'),
      ('rsvps','event_id'), ('rsvps','guest_name'), ('rsvps','status'),
      ('rsvps','party_size'), ('rsvps','adults_count'),
      ('rsvps','children_count'), ('rsvps','created_at')
    ) as v(tbl, col)
  loop
    execute format('select count(*) from public.%I where %I is null',
                   r.tbl, r.col) into n;
    if n = 0 then
      begin
        execute format('alter table public.%I alter column %I set not null',
                       r.tbl, r.col);
      exception when others then
        raise notice 'set not null %.% skipped: %', r.tbl, r.col, sqlerrm;
      end;
    else
      raise notice '%.% still has % null row(s); NOT NULL not applied',
        r.tbl, r.col, n;
    end if;
  end loop;
end;
$$;

-- ----------------------------------------------------------------------------
-- 7. Current CHECK constraints (NOT VALID first, validate if rows comply)
-- ----------------------------------------------------------------------------

select pg_temp.si_add_check('profiles', 'profiles_display_name_len',
  'display_name is null or char_length(display_name) <= 120');
select pg_temp.si_add_check('events', 'events_slug_format',
  'slug ~ ''^[a-z0-9][a-z0-9-]{2,79}$''');
select pg_temp.si_add_check('events', 'events_title_len',
  'char_length(title) between 1 and 200');
select pg_temp.si_add_check('events', 'events_maps_url_https',
  'maps_url is null or maps_url like ''https://%''');
select pg_temp.si_add_check('events', 'events_virtual_url_https',
  'virtual_url is null or virtual_url like ''https://%''');
select pg_temp.si_add_check('events', 'events_accent_color_format',
  'accent_color is null or accent_color ~ ''^#[0-9a-fA-F]{6}$''');
select pg_temp.si_add_check('events', 'events_font_choice_allowed',
  'font_choice is null or font_choice in '
  || '(''font-serif'',''font-script'',''font-modern'',''font-display'')');
select pg_temp.si_add_check('events', 'events_photo_url_len',
  'photo_url is null or char_length(photo_url) <= 1000000');
select pg_temp.si_add_check('events', 'events_status_allowed',
  'status in (''draft'', ''published'', ''cancelled'')');
select pg_temp.si_add_check('guests', 'guests_name_len',
  'char_length(name) between 1 and 120');
select pg_temp.si_add_check('guests', 'guests_email_len',
  'email is null or char_length(email) <= 254');
select pg_temp.si_add_check('guests', 'guests_phone_len',
  'phone is null or char_length(phone) <= 40');
select pg_temp.si_add_check('guests', 'guests_group_name_len',
  'group_name is null or char_length(group_name) <= 80');
select pg_temp.si_add_check('rsvps', 'rsvps_guest_name_len',
  'char_length(guest_name) between 1 and 120');
select pg_temp.si_add_check('rsvps', 'rsvps_email_len',
  'email is null or char_length(email) <= 254');
select pg_temp.si_add_check('rsvps', 'rsvps_status_allowed',
  'status in (''yes'', ''no'', ''maybe'')');
select pg_temp.si_add_check('rsvps', 'rsvps_party_size_check',
  'party_size between 0 and 40');
select pg_temp.si_add_check('rsvps', 'rsvps_adults_count_check',
  'adults_count between 0 and 20');
select pg_temp.si_add_check('rsvps', 'rsvps_children_count_check',
  'children_count between 0 and 20');
select pg_temp.si_add_check('rsvps', 'rsvps_counts_consistent',
  'party_size = adults_count + children_count and '
  || '((status = ''no'' and adults_count = 0 and children_count = 0) '
  || 'or (status <> ''no'' and adults_count >= 1))');
select pg_temp.si_add_check('rsvps', 'rsvps_attendee_names_len',
  'attendee_names is null or char_length(attendee_names) <= 500');
select pg_temp.si_add_check('rsvps', 'rsvps_meal_preference_len',
  'meal_preference is null or char_length(meal_preference) <= 60');
select pg_temp.si_add_check('rsvps', 'rsvps_dietary_len',
  'dietary is null or char_length(dietary) <= 300');
select pg_temp.si_add_check('rsvps', 'rsvps_comment_len',
  'comment is null or char_length(comment) <= 1000');

-- ----------------------------------------------------------------------------
-- 8. Indexes (unique ones guarded) + foreign keys (guarded)
-- ----------------------------------------------------------------------------

create index if not exists events_slug_idx     on public.events (slug);
create index if not exists events_owner_id_idx on public.events (owner_id);
create index if not exists events_status_idx   on public.events (status);
create index if not exists guests_event_id_idx on public.guests (event_id);
create index if not exists rsvps_event_id_idx  on public.rsvps (event_id);
create index if not exists rsvps_status_idx    on public.rsvps (status);

do $$
begin
  begin
    create unique index if not exists events_slug_unique_idx
      on public.events (slug);
  exception when others then
    raise notice 'unique slug index skipped (duplicates remain): %', sqlerrm;
  end;
  begin
    create unique index if not exists guests_event_email_lower_idx
      on public.guests (event_id, lower(email)) where email is not null;
  exception when others then
    raise notice 'unique guest-email index skipped (duplicates remain): %',
      sqlerrm;
  end;
end;
$$;

do $$
declare r record;
begin
  for r in
    select * from (values
      ('profiles', 'profiles_id_fkey',
       'foreign key (id) references auth.users (id) on delete cascade'),
      ('events', 'events_owner_id_fkey',
       'foreign key (owner_id) references public.profiles (id) on delete cascade'),
      ('guests', 'guests_event_id_fkey',
       'foreign key (event_id) references public.events (id) on delete cascade'),
      ('rsvps', 'rsvps_event_id_fkey',
       'foreign key (event_id) references public.events (id) on delete cascade')
    ) as v(tbl, name, def)
  loop
    if not exists (
      select 1 from pg_constraint
       where conname = r.name
         and conrelid = ('public.' || r.tbl)::regclass
    ) and not exists (
      select 1 from pg_constraint
       where contype = 'f'
         and conrelid = ('public.' || r.tbl)::regclass
         and pg_get_constraintdef(oid) like '%' || split_part(r.def, ' references ', 2) || '%'
    ) then
      begin
        execute format('alter table public.%I add constraint %I %s not valid',
                       r.tbl, r.name, r.def);
        execute format('alter table public.%I validate constraint %I',
                       r.tbl, r.name);
      exception when others then
        raise notice 'foreign key % on % skipped/not validated: %',
          r.name, r.tbl, sqlerrm;
      end;
    end if;
  end loop;
end;
$$;

-- ----------------------------------------------------------------------------
-- 9. Triggers (updated_at + auto-profile on signup)
-- ----------------------------------------------------------------------------

create or replace function public.set_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists events_set_updated_at on public.events;
create trigger events_set_updated_at
  before update on public.events
  for each row execute function public.set_updated_at();

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, display_name)
  select new.id,
         coalesce(new.raw_user_meta_data ->> 'display_name', new.email)
   where not exists (
     select 1 from public.profiles p where p.id::text = new.id::text
   );
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ----------------------------------------------------------------------------
-- 10. RLS: enable everywhere, drop ALL existing policies on the four
--     tables, recreate exactly the current set. Ownership comparisons
--     cast to text so they work even if an old id column is text-typed.
-- ----------------------------------------------------------------------------

alter table public.profiles enable row level security;
alter table public.events   enable row level security;
alter table public.guests   enable row level security;
alter table public.rsvps    enable row level security;

do $$
declare r record;
begin
  for r in
    select tablename, policyname from pg_policies
     where schemaname = 'public'
       and tablename in ('profiles', 'events', 'guests', 'rsvps')
  loop
    execute format('drop policy %I on public.%I', r.policyname, r.tablename);
  end loop;
end;
$$;

create policy "profiles_select_own"
  on public.profiles for select to authenticated
  using (auth.uid()::text = id::text);
create policy "profiles_update_own"
  on public.profiles for update to authenticated
  using (auth.uid()::text = id::text)
  with check (auth.uid()::text = id::text);
create policy "profiles_insert_own"
  on public.profiles for insert to authenticated
  with check (auth.uid()::text = id::text);

create policy "events_host_select"
  on public.events for select to authenticated
  using (auth.uid()::text = owner_id::text);
create policy "events_host_insert"
  on public.events for insert to authenticated
  with check (auth.uid()::text = owner_id::text);
create policy "events_host_update"
  on public.events for update to authenticated
  using (auth.uid()::text = owner_id::text)
  with check (auth.uid()::text = owner_id::text);
create policy "events_host_delete"
  on public.events for delete to authenticated
  using (auth.uid()::text = owner_id::text);
create policy "events_anon_select_published"
  on public.events for select to anon, authenticated
  using (status in ('published', 'cancelled'));

create policy "guests_host_all"
  on public.guests for all to authenticated
  using (
    exists (select 1 from public.events e
             where e.id::text = guests.event_id::text
               and e.owner_id::text = auth.uid()::text)
  )
  with check (
    exists (select 1 from public.events e
             where e.id::text = guests.event_id::text
               and e.owner_id::text = auth.uid()::text)
  );

create policy "rsvps_host_all"
  on public.rsvps for all to authenticated
  using (
    exists (select 1 from public.events e
             where e.id::text = rsvps.event_id::text
               and e.owner_id::text = auth.uid()::text)
  )
  with check (
    exists (select 1 from public.events e
             where e.id::text = rsvps.event_id::text
               and e.owner_id::text = auth.uid()::text)
  );
create policy "rsvps_anon_insert_published"
  on public.rsvps for insert to anon, authenticated
  with check (
    exists (select 1 from public.events e
             where e.id::text = rsvps.event_id::text
               and e.status = 'published'
               and e.event_date >= current_date
               and (e.rsvp_deadline is null
                    or e.rsvp_deadline >= current_date))
  );

-- Grants: reset to exactly the current set (service_role untouched).
revoke all on public.profiles, public.events, public.guests, public.rsvps
  from public, anon, authenticated;
grant select on public.events to anon, authenticated;
grant insert on public.rsvps to anon, authenticated;
grant select, insert, update, delete
  on public.profiles, public.events, public.guests, public.rsvps
  to authenticated;

-- ----------------------------------------------------------------------------
-- 11. Storage buckets + policies (already live; re-asserted idempotently)
-- ----------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'invite-photos', 'invite-photos', true, 5242880,
  array['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "invite_photos_public_read" on storage.objects;
create policy "invite_photos_public_read"
  on storage.objects for select to anon, authenticated
  using (bucket_id = 'invite-photos');

drop policy if exists "invite_photos_owner_insert" on storage.objects;
create policy "invite_photos_owner_insert"
  on storage.objects for insert to authenticated
  with check (bucket_id = 'invite-photos'
              and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "invite_photos_owner_update" on storage.objects;
create policy "invite_photos_owner_update"
  on storage.objects for update to authenticated
  using (bucket_id = 'invite-photos'
         and (storage.foldername(name))[1] = auth.uid()::text)
  with check (bucket_id = 'invite-photos'
              and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "invite_photos_owner_delete" on storage.objects;
create policy "invite_photos_owner_delete"
  on storage.objects for delete to authenticated
  using (bucket_id = 'invite-photos'
         and (storage.foldername(name))[1] = auth.uid()::text);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'design-photos', 'design-photos', true, 2097152,
  array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "design_photos_public_read" on storage.objects;
create policy "design_photos_public_read"
  on storage.objects for select to anon, authenticated
  using (bucket_id = 'design-photos');
-- No design-photos write policies: dashboard / service role only.

-- ----------------------------------------------------------------------------
-- 12. Verification notices (read these in the SQL Editor output)
-- ----------------------------------------------------------------------------

do $$
declare
  cols text;
  n_events bigint; n_guests bigint; n_rsvps bigint; n_profiles bigint;
begin
  select string_agg(column_name, ', ' order by ordinal_position)
    into cols
    from information_schema.columns
   where table_schema = 'public' and table_name = 'rsvps';
  select count(*) into n_profiles from public.profiles;
  select count(*) into n_events   from public.events;
  select count(*) into n_guests   from public.guests;
  select count(*) into n_rsvps    from public.rsvps;
  raise notice 'Send Invite reconcile done. profiles=% events=% guests=% rsvps=%',
    n_profiles, n_events, n_guests, n_rsvps;
  raise notice 'public.rsvps columns: %', cols;
end;
$$;
