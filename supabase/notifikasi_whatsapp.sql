-- =====================================================================
-- Notifikasi WhatsApp (resmi, WhatsApp Business Cloud API) untuk penerima Nota Dinas
-- =====================================================================
-- Alur:
--   1. Saat "Tambah Pengajuan", admin mengisi nomor WhatsApp penerima Nodin
--      (kolom pengajuan.nomor_wa_penerima, format 62xxxxxxxxxx).
--   2. Saat aktivitas ke-2 "Make a Nodin to Another Sub Bid" berubah menjadi
--      "selesai", trigger di bawah mengantre dua pesan di tabel notifikasi_wa:
--        - 'nodin'    : dikirim segera (pemberitahuan Nodin + batas SLA)
--        - 'reminder' : dikirim pukul 08.00 WIB pada hari KALENDER ke-4 setelah
--                       fase 2 selesai (3 hari sebelum SLA fase 3 berakhir)
--      SLA fase 3 ("Receive a Nodin from Another Sub Bid") = 7 hari kalender
--      sejak fase 2 selesai. Contoh: fase 2 selesai 15 Des 14.00 WIB ->
--      pengingat 19 Des 08.00 WIB, batas SLA 22 Des 14.00 WIB.
--   3. Edge Function "kirim-notifikasi-wa" (supabase/functions/) mengirim
--      pesan yang sudah jatuh tempo. Fungsi dipanggil:
--        - oleh browser admin tepat setelah fase 2 diselesaikan (segera), dan
--        - oleh pg_cron setiap 10 menit (pengingat & pengiriman ulang).
--   4. Pesan dibatalkan otomatis bila fase 2 dikembalikan ke belum/proses,
--      dan pengingat dibatalkan bila fase 3 sudah selesai.
--
-- Hanya berlaku untuk proses yang berjalan SETELAH skrip ini dipasang:
-- pengajuan yang fase 2-nya sudah selesai sebelumnya tidak dikirimi pesan.
--
-- Cara pakai: Supabase Dashboard > SQL Editor > tempel seluruh isi file ini
-- > Run. Aman dijalankan ulang. Penjadwalan pg_cron ada di
-- supabase/jadwal_notifikasi_wa.sql (dijalankan setelah Edge Function dipasang).
-- =====================================================================


-- ---------- 1. Kolom nomor WhatsApp penerima Nodin ----------
alter table public.pengajuan add column if not exists nomor_wa_penerima text;

alter table public.pengajuan drop constraint if exists pengajuan_nomor_wa_penerima_format;
alter table public.pengajuan add constraint pengajuan_nomor_wa_penerima_format
  check (nomor_wa_penerima is null or nomor_wa_penerima ~ '^62[0-9]{8,13}$');


-- ---------- 2. Tabel antrean & log notifikasi ----------
-- pengajuan_id mengikuti tipe pengajuan.id yang ada (int / bigint / uuid).
do $$
declare
  tipe_id text;
begin
  if to_regclass('public.notifikasi_wa') is not null then
    raise notice 'Tabel notifikasi_wa sudah ada.';
    return;
  end if;

  select format_type(a.atttypid, a.atttypmod) into tipe_id
  from pg_attribute a
  where a.attrelid = 'public.pengajuan'::regclass and a.attname = 'id' and not a.attisdropped;

  execute format($f$
    create table public.notifikasi_wa (
      id              bigint generated always as identity primary key,
      pengajuan_id    %s not null references public.pengajuan(id) on delete cascade,
      jenis           text not null check (jenis in ('nodin', 'reminder')),
      status          text not null default 'menunggu'
                      check (status in ('menunggu', 'mengirim', 'terkirim', 'gagal', 'dibatalkan')),
      dijadwalkan_pada timestamptz not null,
      batas_sla       timestamptz not null,
      nomor_tujuan    text,
      percobaan       int not null default 0,
      dikirim_pada    timestamptz,
      wa_message_id   text,
      keterangan      text,
      dibuat_pada     timestamptz not null default now()
    )$f$, tipe_id);
end $$;

create index if not exists notifikasi_wa_jatuh_tempo
  on public.notifikasi_wa (dijadwalkan_pada) where status = 'menunggu';
create index if not exists notifikasi_wa_pengajuan
  on public.notifikasi_wa (pengajuan_id);


-- ---------- 3. RLS notifikasi_wa ----------
-- Semua pengguna login boleh MEMBACA (untuk menampilkan status di aplikasi).
-- Tidak ada kebijakan insert/update/delete: tabel hanya ditulis oleh trigger
-- (security definer) dan Edge Function (service role).
alter table public.notifikasi_wa enable row level security;

drop policy if exists "notifikasi_wa_select_login" on public.notifikasi_wa;
create policy "notifikasi_wa_select_login" on public.notifikasi_wa
  for select to authenticated using (true);


-- ---------- 4. Trigger: antre / batalkan notifikasi ----------
-- statuses bisa bertipe text[] atau jsonb; to_jsonb() menyamakan keduanya.
-- Indeks jsonb mulai dari 0: ->>1 = fase 2, ->>2 = fase 3.
create or replace function public.antre_notifikasi_wa()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  lama_fase2 text := to_jsonb(old.statuses) ->> 1;
  baru_fase2 text := to_jsonb(new.statuses) ->> 1;
  lama_fase3 text := to_jsonb(old.statuses) ->> 2;
  baru_fase3 text := to_jsonb(new.statuses) ->> 2;
  sla_hari   constant int := 7;  -- SLA fase 3 (hari kalender)
  ingat_hari constant int := 3;  -- pengingat H-3 sebelum SLA berakhir
  jam_ingat  constant time := '08:00';  -- jam kirim pengingat (WIB)
  batas      timestamptz;
  jadwal     timestamptz;
begin
  -- Fase 2 dikembalikan dari "selesai": batalkan semua pesan yang belum terkirim
  if lama_fase2 = 'selesai' and baru_fase2 is distinct from 'selesai' then
    update notifikasi_wa
       set status = 'dibatalkan', keterangan = 'Fase 2 dikembalikan ke ' || coalesce(baru_fase2, '-')
     where pengajuan_id = new.id and status = 'menunggu';
  end if;

  -- Fase 3 selesai: pengingat tidak perlu lagi
  if baru_fase3 = 'selesai' and lama_fase3 is distinct from 'selesai' then
    update notifikasi_wa
       set status = 'dibatalkan', keterangan = 'Fase 3 sudah selesai'
     where pengajuan_id = new.id and jenis = 'reminder' and status = 'menunggu';
  end if;

  -- Fase 2 baru saja selesai: antre notifikasi + pengingat
  if baru_fase2 = 'selesai' and lama_fase2 is distinct from 'selesai'
     and new.nomor_wa_penerima is not null then
    -- Sisa antrean dari siklus sebelumnya (bila ada) dibatalkan
    update notifikasi_wa
       set status = 'dibatalkan', keterangan = 'Diganti siklus baru'
     where pengajuan_id = new.id and status = 'menunggu';

    batas := now() + make_interval(days => sla_hari);
    -- Tanggal WIB fase 2 selesai + 4 hari kalender, pukul 08.00 WIB
    jadwal := (((now() at time zone 'Asia/Jakarta')::date + (sla_hari - ingat_hari)) + jam_ingat)
              at time zone 'Asia/Jakarta';
    insert into notifikasi_wa (pengajuan_id, jenis, dijadwalkan_pada, batas_sla)
    values (new.id, 'nodin',    now(),  batas),
           (new.id, 'reminder', jadwal, batas);
  end if;

  return new;
end;
$$;

revoke all on function public.antre_notifikasi_wa() from public, anon, authenticated;

drop trigger if exists trg_antre_notifikasi_wa on public.pengajuan;
create trigger trg_antre_notifikasi_wa
  after update of statuses on public.pengajuan
  for each row execute function public.antre_notifikasi_wa();


-- ---------- 5. Sesuaikan pengingat yang sudah terantre ----------
-- Pengingat yang masih menunggu dijadwalkan ulang ke 08.00 WIB hari ke-4
-- (batas_sla - 7 hari = waktu fase 2 selesai). Aman dijalankan ulang.
update public.notifikasi_wa
   set dijadwalkan_pada = ((((batas_sla - interval '7 days') at time zone 'Asia/Jakarta')::date + 4) + time '08:00')
                          at time zone 'Asia/Jakarta'
 where jenis = 'reminder' and status = 'menunggu' and percobaan = 0;


-- CEK hasil:
-- select column_name, data_type from information_schema.columns
--  where table_schema = 'public' and table_name = 'pengajuan' and column_name = 'nomor_wa_penerima';
-- select * from public.notifikasi_wa order by id desc limit 20;
