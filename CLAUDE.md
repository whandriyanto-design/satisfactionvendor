# CLAUDE.md — Monitoring Surat Survey Pasar (PLN UIT JBT)

Panduan untuk Claude (dan developer) saat bekerja di repositori ini. Baca seluruh file ini sebelum mengubah kode.

## 1. Ringkasan arsitektur

Aplikasi web satu halaman (single-page) untuk memantau proses surat survey pasar
(SKSO, SPSO, SKKP, SKPV) dari vendor/perusahaan di PT PLN (Persero) UIT JBT.

- **Tanpa build step dan tanpa backend sendiri.** Semua kode (CSS, HTML, JavaScript) ada di
  `index.html`. Tidak ada `package.json`, bundler, atau framework.
- **Backend = Supabase** (Auth + PostgreSQL), diakses langsung dari browser memakai
  `@supabase/supabase-js@2` dari CDN jsDelivr.
- **Hosting:** situs statis yang diambil dari branch `main`. Perubahan baru tampil setelah
  di-merge ke `main`; pengguna mungkin perlu hard refresh (Ctrl+Shift+R).
- **Perlindungan data yang sebenarnya ada di Row Level Security (RLS) Supabase**, bukan di
  JavaScript. Kode di browser hanya mengatur tampilan.

### Struktur file

```
├── index.html                 Seluruh aplikasi: CSS, markup, dan JavaScript
├── supabase/
│   ├── rls_policies.sql       Kebijakan RLS + fungsi public.is_admin() (dijalankan manual di Supabase)
│   ├── tambah_finish_times.sql  Menambah kolom pengajuan.finish_times (dijalankan manual di Supabase)
│   ├── notifikasi_whatsapp.sql  Kolom nomor_wa_penerima, tabel notifikasi_wa (antrean), trigger antre/batal
│   ├── jadwal_notifikasi_wa.sql pg_cron tiap 10 menit memanggil Edge Function (pakai secret di Vault)
│   └── functions/kirim-notifikasi-wa/  Edge Function (Deno) pengirim WhatsApp Cloud API + README pemasangan
├── logo-pln.png               Logo PLN (login & header) — 664 KB, perlu diperkecil
├── logo_danan.png             Logo Danantara (header)
├── logo-tambahan.png          TIDAK dipakai di kode
├── clirit.png                 Favicon (sebenarnya file JPEG 810×1440)
└── CLAUDE.md                  File ini
```

### Isi `index.html` (urutan dari atas ke bawah)

| Bagian | Isi |
|---|---|
| `<style>` | Token tema Cloud Dancer & Slate di `:root`, gaya login, header, kartu statistik, form admin, tabel, detail, pagination, breakpoint `1100px` dan `800px` |
| `#loginPage` | Form email/password |
| `#mainApp` | Header (logo, judul, badge peran, Logout, jam), `#statsArea`, `#adminForms`, filter, `#mainTable`, `#pagination` |
| `SUPABASE CONFIG` | `SUPABASE_URL`, `SUPABASE_ANON_KEY` (kunci *publishable*, memang boleh publik), client dengan sesi di `sessionStorage` |
| Konstanta | `DURASI_JAM` (batas jam per aktivitas), `aktivitasList` (6 aktivitas), `ITEMS_PER_PAGE`, `JENIS_MAP` |
| `HELPER` | `esc()` (escape HTML), `finishTimesOf()`, `formatTanggalSelesai()` (mm/dd/yy lokal), `todayLocal()` (tanggal lokal YYYY-MM-DD), `formatSisaWaktu()` |
| Autentikasi | `doLogin`, `startSession`, `sessionExpired`, `handleAuthError`, `showMainApp`, `logout`, `updateUIByRole`, `checkAdmin` |
| `VALIDASI URUTAN` | `isPreviousStepCompleted`, `canUpdateStatus` |
| `FUNGSI SUPABASE` | `loadData`, `tambahPerusahaan`, `tambahPengajuan`, `updateStatus`, `hapusPengajuan`, `hapusPerusahaan` |
| `FUNGSI RENDER` | `getSummary`, `getPerusahaanSummary`, `renderTable`, `generateDetailHTML`, `toggleDetail`, `exportToCSV` |
| Inisialisasi | Event listener, lalu cek sesi dengan `supabaseClient.auth.getSession()` |

### Model data (Supabase, schema `public`)

| Tabel | Kolom penting |
|---|---|
| `perusahaan` | `id`, `nama` |
| `pengajuan` | `id`, `perusahaan_id` → `perusahaan.id`, `nomor_registrasi`, `jenis_surat`, `tgl_pengajuan`, `statuses` (array 6 elemen: `belum`/`proses`/`selesai`), `start_times` (array 6 elemen ISO timestamp atau `null`), `finish_times` (array 6 elemen: waktu aktivitas diselesaikan atau `null`; tipenya sama dengan `start_times`), `nomor_surat_balasan` |
| `pengajuan` (lanjutan) | `nomor_wa_penerima` (text `62xxxxxxxxxx` atau `null`; check constraint format) |
| `notifikasi_wa` | `id`, `pengajuan_id` → `pengajuan.id` (cascade), `jenis` (`nodin`/`reminder`), `status` (`menunggu`/`mengirim`/`terkirim`/`gagal`/`dibatalkan`), `dijadwalkan_pada`, `batas_sla`, `nomor_tujuan`, `percobaan`, `dikirim_pada`, `wa_message_id`, `keterangan`. Dibaca semua pengguna login; **ditulis hanya** oleh trigger (security definer) dan Edge Function (service role) |
| `user_roles` | `user_id` (uuid = `auth.users.id`), `role` (`'admin'`; selain itu dianggap viewer) |

### Alur bisnis

1. Setiap pengajuan melewati 6 aktivitas **berurutan** (`aktivitasList`). Tiap aktivitas: Belum → Proses → Selesai.
2. Saat aktivitas mulai "proses", waktu mulai disimpan di `start_times[i]`. Lewat dari `DURASI_JAM[i]` jam → status Terlambat.
3. Saat admin menekan Update dengan status "selesai", waktu saat itu disimpan di `finish_times[i]` dan ditampilkan di kolom **Waktu Selesai** dengan format `mm/dd/yy` (zona waktu perangkat; tooltip berisi tanggal & jam lengkap). Bila aktivitas dikembalikan ke "belum"/"proses", `finish_times[i]` dikosongkan. Aktivitas yang selesai sebelum kolom ini ada tampil "Tidak tercatat".
   - Aplikasi mendeteksi kolom lewat `kolomFinishTersedia` (diisi di `loadData`). Selama kolom belum ada di database, `finish_times` tidak dikirim saat insert/update sehingga aplikasi tetap berjalan.
4. Aktivitas ke-5 ("Sent a letter to Vendor") hanya bisa diselesaikan bila **Nomor Surat Balasan** diisi; nomor surat dan status disimpan dalam **satu** update.
5. "Belum" hanya boleh dipilih bila semua aktivitas sesudahnya masih "Belum".
6. **Notifikasi WhatsApp penerima Nodin** (WhatsApp Business Cloud API, resmi):
   - Nomor diisi admin di form Tambah Pengajuan (boleh diubah dari Detail lewat `ubahNomorWa`). Dinormalisasi oleh `normalisasiNomorWa` (sama dengan `logika.ts` di Edge Function).
   - Saat aktivitas 2 menjadi "selesai" dan nomor ada: `updateStatus` sekaligus memulai aktivitas 3 ("proses", `start_times[2]` = waktu fase 2 selesai), sehingga SLA fase 3 (`DURASI_JAM[2]` = 168 jam = 7 hari kalender) berjalan dari saat Nodin dikirim. Trigger `antre_notifikasi_wa` mengantre pesan `nodin` (segera) dan `reminder` (pukul 08.00 WIB pada hari kalender ke-4 setelah fase 2 selesai = H-3 batas SLA); browser lalu memanggil Edge Function agar pesan langsung terkirim, dan pg_cron mengirim sisanya.
   - Pesan menunggu dibatalkan bila fase 2 dikembalikan dari "selesai"; pengingat dibatalkan bila fase 3 selesai. Edge Function memeriksa ulang kondisi sebelum mengirim.
   - Fitur aktif bila kolom ada (`kolomWaTersedia`, dicek di `loadData`); tanpa skrip SQL aplikasi berjalan seperti sebelumnya.
   - Token WhatsApp, `CRON_SECRET`, dan `service_role` **hanya** di Supabase secrets/Vault, tidak pernah di browser atau repositori.
   - Viewer melihat nomor disamarkan (`tampilNomorWa`); ini hanya tampilan, kolom tetap terbaca lewat API oleh pengguna login.
7. Status perusahaan diturunkan dari pengajuannya: ada terlambat → "Ada terlambat"; ada proses → "Sedang proses"; semua selesai → "Semua selesai".

## 2. Aturan keamanan (WAJIB)

1. **Peran admin selalu diverifikasi lewat Supabase.**
   - Saat halaman dibuka: `supabaseClient.auth.getSession()` → `startSession(user)` → baca `user_roles` dari database.
   - **Jangan pernah** menyimpan atau membaca peran dari `localStorage`/`sessionStorage`/cookie/URL sebagai sumber kebenaran. Nilai seperti itu bisa diubah pengguna.
   - Bila peran gagal dibaca, default ke `viewer` (gagal = akses paling kecil).
   - `userRole`, `checkAdmin()`, dan `updateUIByRole()` **hanya** untuk tampilan. Jangan menganggapnya sebagai pengaman.
2. **Pengaman sebenarnya adalah RLS** di `supabase/rls_policies.sql`:
   - `authenticated`: boleh `select` di `perusahaan` dan `pengajuan`.
   - `insert`/`update`/`delete` hanya bila `public.is_admin()` bernilai true.
   - `user_roles`: pengguna hanya boleh membaca barisnya sendiri; **tidak ada** kebijakan insert/update/delete (peran diubah lewat Dashboard).
   - `anon` (belum login): tidak boleh membaca apa pun.
   - Setiap fitur baru yang menulis ke database harus tetap lolos aturan ini. Jangan menambah kebijakan yang longgar (mis. `using (true)` untuk insert/update/delete): kebijakan RLS bersifat OR, satu kebijakan longgar membuka semuanya.
3. **Update/hapus yang ditolak RLS tidak menghasilkan error**, hanya 0 baris. Selalu tambahkan `.select('id')` lalu cek jumlah baris, dan tampilkan `TIDAK_ADA_IZIN` bila kosong (contoh: `updateStatus`, `hapusPengajuan`, `hapusPerusahaan`).
4. **Cegah XSS.** Semua teks yang berasal dari database atau input pengguna harus melalui `esc()` sebelum masuk ke `innerHTML`, atau gunakan `textContent`. Nilai numerik di atribut `onclick` dibungkus `Number(...)`.
5. **Cegah saling timpa antar admin.** Sebelum menulis ulang array `statuses`/`start_times`, baca ulang baris dari database dan bandingkan dengan data yang sedang ditampilkan (lihat `updateStatus`). Bila berbeda, batalkan dan panggil `loadData()`.
6. **Sesi habis** → gunakan `handleAuthError(error)` pada setiap error dari Supabase agar pengguna dikembalikan ke halaman login.
7. **Kunci & rahasia:** `SUPABASE_ANON_KEY` adalah kunci publik dan boleh ada di kode. **Jangan pernah** menaruh `service_role` key, password database, atau token pribadi di repositori ini.

## 3. Standar penulisan kode

### Bahasa
- **Komentar kode, pesan `alert`/`confirm`/`prompt`, label UI, dan pesan commit: Bahasa Indonesia.**
- Nama aktivitas di `aktivitasList` tetap dalam Bahasa Inggris (sudah dipakai di data dan laporan).
- Nama variabel/fungsi mengikuti gaya yang ada: camelCase, campuran Indonesia (`tambahPengajuan`, `semuaPengajuan`) — pertahankan, jangan mengganti nama massal.

### JavaScript
- JavaScript biasa (tanpa framework, tanpa TypeScript), langsung di `<script>` dalam `index.html`.
- Semua akses database lewat `supabaseClient`; tangani `error` di setiap pemanggilan.
- Fungsi yang dipanggil dari atribut `onclick` di HTML hasil render harus ada di `window` (lihat blok "Expose functions to global").
- Gunakan `aktivitasList.length` alih-alih menulis angka `6` di kode baru.
- Tanggal "hari ini" untuk disimpan: pakai `todayLocal()`, **bukan** `new Date().toISOString().split('T')[0]` (itu UTC, mundur sehari sebelum 07:00 WIB).
- Fungsi admin diawali `if (!checkAdmin()) return;` (untuk tampilan), tetapi tetap mengandalkan RLS.
- Setelah perubahan data, panggil `await loadData()` agar tampilan sinkron.

### Tampilan UI
- **Tema: Cloud Dancer & Slate Minimalist (mode terang).** Kanvas putih gading, tipografi dan garis batas abu-abu kebiruan (slate), tata letak kartu ala bento grid (setiap bagian adalah kartu bergaris tipis di atas kanvas, tanpa bayangan tebal).
- Semua warna lewat variabel CSS di `:root`; **jangan menulis kode warna langsung** di CSS, atribut `style`, atau JavaScript (gunakan kelas, mis. `.role-badge.admin`).
  - Kanvas & permukaan: `--canvas` (#f0eee9, latar halaman), `--surface` (#faf9f6, kartu), `--surface-sunken` (#f4f2ed, area dalam kartu/header tabel).
  - Slate: `--ink` (#1e293b, judul/teks utama), `--slate` (#334155, tombol utama), `--slate-hover`, `--muted` (#5b6678, teks sekunder/label), `--line` (garis kartu), `--line-soft` (garis antarbaris), `--focus` (cincin fokus).
  - Status (diredam): `--ok`/`--ok-bg`, `--warn`/`--warn-bg`, `--bad`/`--bad-bg`, `--idle`/`--idle-bg`.
  - Jangan menambah warna baru tanpa alasan; warna cerah hanya dari logo.
- Kontras teks minimal 4.5:1 (WCAG AA) di semua latar (`--surface`, `--canvas`, `--surface-sunken`, latar badge). Cek ulang bila mengubah warna.
- Status memakai kelas badge yang sudah ada: `status-belum`, `status-proses`, `status-terlambat`, `status-selesai`.
- Tombol: `.btn .btn-green` (aksi utama/tambah, isi slate), `.btn .btn-navy` (aksi sekunder, bergaris), `.detail-btn`, `.hapus-btn` / `.hapus-pengajuan-btn` (bergaris merah redam). Nama kelas lama dipertahankan agar markup tidak berubah.
- Kartu bento: `.header`, `.stat-card` (garis warna tipis di atas menandai status), `.form-tambah` (form admin dengan `<h3>` + `.field` berlabel), `.filter-bar`, `.table-wrap`. Jarak antarkartu diatur `gap` di `.app-container`.
- Setiap input form wajib punya `<label>`.
- Ikon memakai emoji (🏢 📄 ⏳ ⚠️ ✅ 📊 🗑 📋), konsisten dengan yang ada.
- Responsif: cek di lebar ≥1100px, 800–1100px, dan HP (±390px). Di HP kolom `.col-status` disembunyikan dan tabel aktivitas bisa digeser ke samping.
- Identitas PLN ditampilkan lewat logo (PLN dan Danantara di header, PLN di halaman login); palet aplikasi tetap netral slate.

### Pengujian
- Tidak ada test suite di repositori. Uji perubahan dengan membuka `index.html` di browser.
- Untuk uji otomatis tanpa akun Supabase, gunakan Playwright dan cegat request ke `**/supabase-js@2` dengan Supabase tiruan (mock `createClient` yang menyediakan `auth.getSession`, `auth.onAuthStateChange`, `from().select/update/delete/insert/eq/maybeSingle`).
- Uji minimal: tampilan Admin vs Viewer, alur 6 aktivitas, XSS (nama berisi `<img onerror>`), dan tampilan HP.

## 4. Sebelum mengubah struktur database atau logika autentikasi

### Database
- [ ] Cek kebijakan yang ada di Supabase SQL Editor:
      `select tablename, policyname, cmd, roles, qual, with_check from pg_policies where schemaname = 'public';`
- [ ] Tabel baru: aktifkan RLS (`alter table ... enable row level security`) dan tambahkan kebijakan dengan pola yang sama di `supabase/rls_policies.sql` — select untuk `authenticated`, tulis hanya untuk `public.is_admin()`.
- [ ] Mengubah panjang/urutan aktivitas: `statuses`, `start_times`, dan `finish_times` di **data lama** juga harus dimigrasi (termasuk nilai default kolom `finish_times`); `DURASI_JAM`, `aktivitasList`, dan nilai awal di `tambahPengajuan` harus selaras.
- [ ] Mengganti nama kolom/tabel: cari semua pemakaian di `index.html` (`from('...')`, `.eq('...')`, properti objek) dan di `rls_policies.sql`.
- [ ] `hapusPerusahaan` hanya menghapus baris `perusahaan`; pengajuannya ikut terhapus hanya bila foreign key `pengajuan.perusahaan_id` memakai `ON DELETE CASCADE` (belum diverifikasi di database). Cek sebelum mengubah relasi ini.
- [ ] Perbarui `supabase/rls_policies.sql` agar tetap mencerminkan kondisi database, dan pastikan skrip aman dijalankan ulang (`drop policy if exists` sebelum `create policy`).
- [ ] Perubahan SQL dijalankan manual di Supabase; catat di deskripsi PR langkah yang harus dilakukan.

### Autentikasi & peran
- [ ] Pastikan setiap admin punya baris `role = 'admin'` di `user_roles` **sebelum** mengubah kebijakan, agar admin tidak terkunci.
- [ ] Jangan menambah kebijakan yang membolehkan pengguna menulis ke `user_roles` sendiri (dulu ada "Users can insert own role" — itu celah eskalasi ke admin dan sudah harus dihapus).
- [ ] Bila menambah peran baru (mis. `supervisor`), ubah `startSession`, `updateUIByRole`, `checkAdmin`, **dan** fungsi/kebijakan RLS terkait.
- [ ] Sesi Supabase sengaja disimpan di `sessionStorage` (tutup tab = keluar). Mengganti ke `localStorage` mengubah perilaku login di komputer bersama — diskusikan dulu.
- [ ] Uji dengan dua akun nyata (admin dan viewer): viewer harus mendapat pesan "Perubahan ditolak oleh server" saat mencoba menulis.

## 5. Hal yang diketahui belum ditangani

- Masih ada jeda singkat antara cek konflik dan penyimpanan di `updateStatus`; penutupan penuh butuh fungsi RPC di database.
- Perubahan dari admin lain tidak muncul otomatis (belum memakai Supabase Realtime); "Sisa Waktu" hanya dihitung ulang saat data dimuat.
- Export CSV: tanda kutip belum di-escape, belum ada BOM untuk Excel, status masih kode internal.
- Tombol Tambah belum dinonaktifkan selama proses dan belum ada cek duplikat nomor registrasi; kuota 500 hanya ditampilkan.
- `logo-pln.png` terlalu besar; `logo-tambahan.png` tidak dipakai; favicon berupa JPEG.
- Versi `supabase-js` dari CDN belum dikunci ke versi pasti.
