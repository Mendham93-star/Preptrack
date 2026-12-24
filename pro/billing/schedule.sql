-- OWNER project only. Install pg_cron and pg_net, then create Vault secrets in Dashboard:
--   preptrack_billing_url = https://YOUR-OWNER-PROJECT.supabase.co/functions/v1/preptrack-billing
--   preptrack_billing_cron_secret = same 32+ character random secret as Edge function.
-- Deploy Edge function with JWT verification disabled; its own secret check is mandatory.
-- This job runs hourly; the RPC determines calendar date in Europe/London, enforces
-- 20th reminders / 1st invoices, handles catch-up, and prevents duplicates.
-- Inspect existing cron jobs before executing. Do not duplicate the same job.
select cron.schedule('preptrack-owner-billing-hourly','5 * * * *',$$
 select net.http_post(
  url := (select decrypted_secret from vault.decrypted_secrets where name='preptrack_billing_url'),
  headers := jsonb_build_object('Content-Type','application/json',
     'x-billing-secret',(select decrypted_secret from vault.decrypted_secrets where name='preptrack_billing_cron_secret')),
  body := '{}'::jsonb,
  timeout_milliseconds := 60000
 );
$$);
