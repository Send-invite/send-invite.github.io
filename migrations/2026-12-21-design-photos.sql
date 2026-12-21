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

-- Sanity check afterwards:
--   select id, public, file_size_limit from storage.buckets
--    where id = 'design-photos';
--   select policyname, cmd, roles from pg_policies
--    where schemaname = 'storage' and tablename = 'objects'
--      and policyname like 'design_photos%';
