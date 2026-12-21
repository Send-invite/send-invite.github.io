-- Send Invite — event photo storage for thumbnails + shared-link previews
-- ============================================================================
-- Run once in the Supabase SQL Editor (idempotent; safe to re-run).
--
-- Creates a PUBLIC storage bucket "invite-photos". Public read is intended:
-- the event photo is the Open Graph preview image when an invite link is
-- shared on WhatsApp/Facebook/iMessage, and those crawlers are
-- unauthenticated. Only the photo the host uploaded is public — guest
-- lists, RSVPs, and counts remain host-only (see supabase-schema.sql).
--
-- Writes are owner-scoped: an authenticated user may insert/update/delete
-- only objects under their own folder, invite-photos/<auth.uid()>/...
-- The app uploads to invite-photos/<user_id>/<event-slug>.jpg and stores
-- the resulting public URL in events.photo_url.
-- ============================================================================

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
