-- =====================================================================
-- Riwayat kunjungan viewer ("buku tamu" aplikasi)
-- =====================================================================
-- Mencatat setiap sesi login viewer: waktu, email, alamat IP, perangkat.
-- 1 kunjungan = 1 kali login. Me-refresh halaman tidak menambah hitungan.
-- Login admin tidak dicatat.
--
-- Siapa boleh melihat apa:
--   ADMIN  : seluruh riwayat, termasuk IP.
--   VIEWER : hanya angka total, tanpa IP.
-- Tidak ada yang bisa menulis langsung ke tabel ini; pencatatan hanya
-- lewat fungsi catat_kunjungan(), dan IP-nya dibaca oleh server.
--
-- Cara pakai: Supabase Dashboard > SQL Editor > tempel seluruh isi file
-- ini > Run. Aman dijalankan ulang. Tidak mengubah tabel yang sudah ada.
-- Membutuhkan fungsi public.is_admin() dari rls_policies.sql.
-- =====================================================================

create table if not exists public.riwayat_kunjungan (
  id         bigint generated always as identity primary key,
  waktu      timestamptz not null default now(),
  session_id text not null unique,   -- mencegah satu login terhitung dua kali
  user_id    uuid,
  email      text,
  ip         text,
  perangkat  text
);

create index if not exists riwayat_kunjungan_waktu_idx on public.riwayat_kunjungan (waktu desc);

-- ---------- Izin ----------
alter table public.riwayat_kunjungan enable row level security;
revoke all on public.riwayat_kunjungan from public, anon, authenticated;
grant select on public.riwayat_kunjungan to authenticated;

drop policy if exists "riwayat_kunjungan_select_admin" on public.riwayat_kunjungan;
create policy "riwayat_kunjungan_select_admin" on public.riwayat_kunjungan
  for select to authenticated using (public.is_admin());

-- ---------- Catat kunjungan (viewer) dan kembalikan jumlahnya ----------
-- SECURITY DEFINER agar viewer bisa tercatat tanpa diberi izin menulis ke tabel.
create or replace function public.catat_kunjungan()
returns json
language plpgsql
security definer
set search_path = ''
as $$
declare
  h   json := nullif(current_setting('request.headers', true), '')::json;
  sid text := auth.jwt() ->> 'session_id';
begin
  if auth.uid() is null then
    raise exception 'Harus login';
  end if;

  if sid is not null and not public.is_admin() then
    insert into public.riwayat_kunjungan (session_id, user_id, email, ip, perangkat)
    values (
      sid, auth.uid(), auth.jwt() ->> 'email',
      -- cf-connecting-ip diisi Cloudflare; x-forwarded-for hanya cadangan karena bisa dipalsukan
      left(trim(coalesce(h ->> 'cf-connecting-ip', split_part(h ->> 'x-forwarded-for', ',', 1))), 64),
      left(h ->> 'user-agent', 400)
    )
    on conflict (session_id) do nothing;
  end if;

  return (
    select json_build_object(
      'total', count(*),
      'hari_ini', count(*) filter (
        where (waktu at time zone 'Asia/Jakarta')::date = (now() at time zone 'Asia/Jakarta')::date)
    )
    from public.riwayat_kunjungan
  );
end $$;

revoke all on function public.catat_kunjungan() from public, anon;
grant execute on function public.catat_kunjungan() to authenticated;

-- ---------- Salin sesi viewer yang masih tersimpan di Supabase ----------
insert into public.riwayat_kunjungan (waktu, session_id, user_id, email, ip, perangkat)
select s.created_at, s.id::text, s.user_id, u.email, host(s.ip), left(s.user_agent, 400)
from auth.sessions s
join auth.users u on u.id = s.user_id
where not exists (
  select 1 from public.user_roles r where r.user_id = s.user_id and r.role = 'admin')
order by s.created_at
on conflict (session_id) do nothing;

-- Agar API langsung mengenali tabel dan fungsi baru
notify pgrst, 'reload schema';

-- Hasil: jumlah kunjungan yang sudah tercatat
select count(*) as kunjungan_tercatat from public.riwayat_kunjungan;
