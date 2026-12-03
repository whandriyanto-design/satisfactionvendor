-- =====================================================================
-- Tambah kolom pengajuan.finish_times (waktu selesai per aktivitas)
-- =====================================================================
-- Kolom ini sejajar dengan start_times: 6 elemen, satu per aktivitas,
-- berisi waktu saat admin menekan "Update" dengan status "Selesai",
-- atau null bila aktivitas belum selesai.
--
-- Tipe kolom disamakan otomatis dengan tipe start_times yang sudah ada
-- (text[], timestamptz[], atau jsonb), sehingga aplikasi membaca keduanya
-- dengan cara yang sama.
--
-- Cara pakai: Supabase Dashboard > SQL Editor > tempel seluruh isi file
-- ini > Run. Aman dijalankan ulang. Tidak mengubah data yang sudah ada:
-- aktivitas yang selesai sebelum kolom ini ada akan tampil
-- "Tidak tercatat" di kolom Waktu Selesai.
--
-- Tidak perlu mengubah kebijakan RLS: kolom baru otomatis mengikuti
-- kebijakan tabel pengajuan (hanya admin yang boleh menulis).
-- =====================================================================

do $$
declare
  tipe text;
begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'pengajuan' and column_name = 'finish_times'
  ) then
    raise notice 'Kolom finish_times sudah ada, tidak ada yang diubah.';
    return;
  end if;

  -- Ambil tipe start_times persis seperti di database (mis. text[], timestamp with time zone[], jsonb)
  select format_type(a.atttypid, a.atttypmod) into tipe
  from pg_attribute a
  where a.attrelid = 'public.pengajuan'::regclass and a.attname = 'start_times' and not a.attisdropped;

  if tipe is null then
    raise exception 'Kolom public.pengajuan.start_times tidak ditemukan.';
  end if;

  if tipe in ('json', 'jsonb') then
    execute format(
      'alter table public.pengajuan add column finish_times %s not null default %L::%s',
      tipe, '[null,null,null,null,null,null]', tipe);
  else
    execute format(
      'alter table public.pengajuan add column finish_times %s not null default array[null,null,null,null,null,null]::%s',
      tipe, tipe);
  end if;

  raise notice 'Kolom finish_times ditambahkan dengan tipe %.', tipe;
end $$;

-- CEK hasil:
-- select column_name, data_type, column_default
-- from information_schema.columns
-- where table_schema = 'public' and table_name = 'pengajuan' and column_name in ('start_times', 'finish_times');
