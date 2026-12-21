-- Send Invite — automatic cleanup: delete invitations 60 days after the
-- event date (guests/RSVPs cascade, photo removed via Storage API).
-- ============================================================================
-- Mechanism (free tier, no new accounts):
--   pg_cron (daily 03:17 UTC) -> pg_net HTTP POST -> Edge Function
--   "cleanup-expired" (supabase/functions/cleanup-expired/index.ts),
--   which does the actual deletion with the service role.
--
-- Why not pure SQL? Deleting event rows in SQL is fine, but deleting
-- storage.objects rows in SQL only removes metadata and ORPHANS the
-- photo bytes in S3 (they keep counting against storage quota forever).
-- The Edge Function removes photos through the Storage API first, then
-- deletes the event rows, so nothing is orphaned and nothing half-deletes.
--
-- Deploy order:
--   1. Deploy the Edge Function (Verify JWT ON — the default):
--        supabase functions deploy cleanup-expired
--      (or Dashboard -> Edge Functions -> cleanup-expired -> deploy file,
--       confirm "Verify JWT" is ON.)
--   2. Store the service_role key in Vault ONCE. Get it from Dashboard ->
--      Project Settings -> API -> service_role, then run in SQL Editor
--      (paste the real key only there — never commit it anywhere):
--        select vault.create_secret('<service_role key>',
--                                   'send_invite_service_role_key');
--      If the secret already exists, update it instead:
--        select vault.update_secret(
--          (select id from vault.secrets
--            where name = 'send_invite_service_role_key'),
--          '<service_role key>');
--   3. Run this whole file in the SQL Editor. Idempotent; safe to re-run.
--      If step 2 was skipped, the daily job fails (null auth header /
--      401) and deletes nothing until the secret exists — fail-safe,
--      not fail-open.
-- ============================================================================

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- Fast expiry scans as the events table grows.
create index if not exists events_event_date_idx
  on public.events (event_date);

-- (Re)schedule the daily cleanup. Unschedule first so re-running this
-- file never stacks duplicate jobs.
do $$
begin
  if exists (select 1 from cron.job where jobname = 'send-invite-cleanup') then
    perform cron.unschedule('send-invite-cleanup');
  end if;
end $$;

select cron.schedule(
  'send-invite-cleanup',
  '17 3 * * *',  -- daily 03:17 UTC
  $$
  select net.http_post(
    url := 'https://nlqqukqwdgshzxorsrfh.supabase.co/functions/v1/cleanup-expired',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'apikey', (select decrypted_secret from vault.decrypted_secrets
                  where name = 'send_invite_service_role_key'),
      'Authorization', 'Bearer ' || (select decrypted_secret
                                       from vault.decrypted_secrets
                                      where name = 'send_invite_service_role_key')
    ),
    body := '{}'::jsonb,
    timeout_milliseconds := 30000
  );
  $$
);

-- ============================================================================
-- Verification (run manually after deploying; all read-only):
--
--   -- Job exists and is active:
--   select jobname, schedule, active from cron.job
--    where jobname = 'send-invite-cleanup';
--
--   -- Vault secret present (name only, never print the value):
--   select name from vault.secrets
--    where name = 'send_invite_service_role_key';
--
--   -- Dry run: what WOULD be deleted right now (expect 0 today):
--   select count(*) from public.events
--    where event_date < current_date - 60
--       or (event_date is null and status = 'draft'
--           and updated_at < now() - interval '90 days');
--
--   -- After the first 03:17 UTC run: scheduler + HTTP outcome
--   -- (net._http_response rows are kept ~6 hours):
--   select status, return_message, start_time
--     from cron.job_run_details
--    where jobid = (select jobid from cron.job
--                    where jobname = 'send-invite-cleanup')
--    order by start_time desc limit 5;
--   select status_code, content from net._http_response
--    order by created desc limit 5;
--   -- Expect 200 with {"deleted_events":N,"deleted_photos":M,...}.
--   -- Edge Function logs (Dashboard -> Edge Functions -> cleanup-expired
--   -- -> Logs) show the same counts line daily.
--
--   -- Manual one-off run (optional): Dashboard -> Integrations -> Cron
--   -- -> send-invite-cleanup -> Run now, or invoke the function with the
--   -- service_role key. Safe: criteria are fixed, re-runs are no-ops.
--
--   -- Turn it off:
--   -- select cron.unschedule('send-invite-cleanup');
-- ============================================================================
