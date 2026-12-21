-- Send Invite migration — adult/kid RSVP counts (2026-12-21)
-- ============================================================================
-- Run in Supabase SQL Editor BEFORE (or together with) deploying the updated
-- index.html. The app also retries without adults_count if this has not run
-- yet, so guest RSVPs keep working either way — but run it so adult/kid
-- breakdowns are stored.
--
-- What it does (idempotent — safe to re-run):
--   1. Adds rsvps.adults_count (adults incl. the responder; kids stay in
--      children_count; party_size remains the total = adults + kids).
--   2. Backfills existing rows. Old semantics: party_size was labelled
--      "Party size (incl. you)" and children were asked separately, so
--      kids are treated as part of that total:
--        adults = greatest(party_size - children_count, 1)  for yes/maybe
--        adults = kids = party_size = 0                     for no
--      party_size is then recomputed as adults + kids (only changes rows
--      where children_count >= party_size, i.e. the old numbers could not
--      have included the responder as an adult).
--   3. Relaxes party_size to 0..40 (0 for "no"), caps adults/kids at 20
--      each, and enforces consistency between the three counts.
-- No data is deleted; no policies or grants change (guest privacy is
-- unchanged: anon still cannot select guests or rsvps).
-- ============================================================================

-- 1. New column (nullable first so backfill can tell old rows apart).
alter table public.rsvps
  add column if not exists adults_count int;

-- 2. Drop the old party_size check (1..20) before writing 0s / totals > 20.
alter table public.rsvps drop constraint if exists rsvps_party_size_check;
alter table public.rsvps drop constraint if exists rsvps_adults_count_check;
alter table public.rsvps drop constraint if exists rsvps_children_count_check;
alter table public.rsvps drop constraint if exists rsvps_counts_consistent;

-- 3. Backfill rows that predate adults_count.
update public.rsvps
   set adults_count = 0, children_count = 0, party_size = 0
 where status = 'no' and adults_count is null;

update public.rsvps
   set adults_count = greatest(party_size - children_count, 1)
 where status <> 'no' and adults_count is null;

-- Keep the total consistent with the breakdown.
update public.rsvps
   set party_size = adults_count + children_count
 where party_size <> adults_count + children_count;

-- 4. Defaults + NOT NULL for future inserts.
alter table public.rsvps alter column adults_count set default 1;
alter table public.rsvps alter column adults_count set not null;

-- 5. Range + consistency checks (same as supabase-schema.sql).
alter table public.rsvps
  add constraint rsvps_party_size_check     check (party_size between 0 and 40),
  add constraint rsvps_adults_count_check   check (adults_count between 0 and 20),
  add constraint rsvps_children_count_check check (children_count between 0 and 20),
  add constraint rsvps_counts_consistent check (
    party_size = adults_count + children_count
    and ((status = 'no'  and adults_count = 0 and children_count = 0)
         or (status <> 'no' and adults_count >= 1))
  );

-- Sanity check (optional): should return 0 rows.
-- select id, status, party_size, adults_count, children_count
--   from public.rsvps
--  where party_size <> adults_count + children_count;
