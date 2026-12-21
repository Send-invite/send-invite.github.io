-- Send Invite: align live DB with the app (2026-12-21).
-- Live schema used venue_name/contact_info and a legacy category list;
-- the app writes venue/contact and display categories. Idempotent.
begin;

alter table public.events add column if not exists venue text;
alter table public.events add column if not exists contact text;
alter table public.guests add column if not exists phone text;
alter table public.guests add column if not exists group_name text;

update public.events set venue = venue_name where venue is null and venue_name is not null;
update public.events set contact = contact_info where contact is null and contact_info is not null;

alter table public.events drop constraint if exists events_category_check;
alter table public.events add constraint events_category_check check (
  category in ('Birthday','Wedding','Baby Shower','Bridal Shower','Anniversary',
               'Graduation','Housewarming','Holiday','Kids','Corporate',
               'wedding','birthday','baby-shower','housewarming','corporate',
               'graduation','other')
);

-- Remove legacy duplicate policies keyed on is_published (app uses status).
drop policy if exists "events_select_published_or_own" on public.events;
drop policy if exists "rsvps_insert_published" on public.rsvps;
drop policy if exists "rsvps_delete_owner" on public.rsvps;
drop policy if exists "rsvps_select_owner" on public.rsvps;

-- Guest RSVP insert: published events only, before the RSVP deadline.
drop policy if exists "rsvps_insert_public" on public.rsvps;
create policy "rsvps_insert_public" on public.rsvps
  for insert to anon, authenticated
  with check (exists (
    select 1 from public.events e
    where e.id = rsvps.event_id
      and e.status = 'published'
      and (e.rsvp_deadline is null or e.rsvp_deadline >= current_date)
  ));

-- Keep legacy is_published in sync with status for any old readers.
create or replace function public.si_sync_is_published()
returns trigger language plpgsql as $$
begin
  new.is_published := (new.status = 'published');
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists si_events_sync on public.events;
create trigger si_events_sync before insert or update on public.events
  for each row execute function public.si_sync_is_published();

create unique index if not exists guests_event_email_lower_idx
  on public.guests (event_id, lower(email)) where email is not null;

grant select on public.events to anon, authenticated;
grant insert on public.rsvps to anon, authenticated;
grant select, insert, update, delete on public.events, public.guests, public.rsvps to authenticated;
grant select, insert, update on public.profiles to authenticated;

commit;

-- Verification (should return venue, contact, phone, group_name rows):
select table_name, column_name from information_schema.columns
where table_schema = 'public'
  and ((table_name = 'events' and column_name in ('venue','contact'))
    or (table_name = 'guests' and column_name in ('phone','group_name')))
order by table_name, column_name;
