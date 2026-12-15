-- =====================================================================
-- Jadwal pg_cron: panggil Edge Function "kirim-notifikasi-wa" tiap 10 menit
-- =====================================================================
-- Jalankan SETELAH:
--   1. supabase/notifikasi_whatsapp.sql
--   2. Edge Function kirim-notifikasi-wa dipasang dan secret-nya diisi
--      (lihat supabase/functions/kirim-notifikasi-wa/README.md)
--
-- Sebelum menjalankan skrip ini, simpan dua nilai di Supabase Vault
-- (Dashboard > Project Settings > Vault, atau SQL di bawah). Nilai TIDAK
-- ditulis di repositori ini:
--   select vault.create_secret('https://<project-ref>.supabase.co', 'project_url');
--   select vault.create_secret('<string acak panjang, sama dengan CRON_SECRET>', 'wa_cron_secret');
--
-- Aman dijalankan ulang (jadwal lama dengan nama yang sama diganti).
-- =====================================================================

create extension if not exists pg_cron;
create extension if not exists pg_net;

select cron.unschedule('kirim-notifikasi-wa')
where exists (select 1 from cron.job where jobname = 'kirim-notifikasi-wa');

select cron.schedule(
  'kirim-notifikasi-wa',
  '*/10 * * * *',
  $$
  select net.http_post(
    url     := (select decrypted_secret from vault.decrypted_secrets where name = 'project_url')
               || '/functions/v1/kirim-notifikasi-wa',
    headers := jsonb_build_object(
                 'Content-Type', 'application/json',
                 'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'wa_cron_secret')),
    body    := '{}'::jsonb
  );
  $$
);

-- CEK:
-- select jobid, jobname, schedule from cron.job;
-- select * from cron.job_run_details order by start_time desc limit 10;
-- select id, status_code, content from net._http_response order by id desc limit 10;
