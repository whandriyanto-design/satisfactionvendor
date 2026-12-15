# Edge Function `kirim-notifikasi-wa`

Mengirim notifikasi WhatsApp resmi (WhatsApp Business **Cloud API** dari Meta) kepada
penerima Nota Dinas:

| Jenis | Kapan dikirim | Isi |
|---|---|---|
| `nodin` | Segera setelah aktivitas 2 "Make a Nodin to Another Sub Bid" diselesaikan | Pemberitahuan Nodin + batas SLA |
| `reminder` | Pukul **08.00 WIB** pada hari **kalender** ke-4 setelah fase 2 selesai (3 hari sebelum SLA fase 3 berakhir) | Pengingat batas SLA |

SLA fase 3 "Receive a Nodin from Another Sub Bid" = **7 hari kalender** sejak fase 2 selesai.
Contoh: fase 2 selesai Selasa 15 Des 14.00 WIB → pengingat Sabtu 19 Des 08.00 WIB (terkirim
paling lambat ±08.10 karena jadwal pemeriksaan tiap 10 menit) → batas SLA Selasa 22 Des 14.00 WIB.
Hari libur dan akhir pekan tetap dihitung (hari kalender).
Pengingat batal otomatis bila fase 3 sudah selesai, dan semua pesan batal bila fase 2
dikembalikan ke Belum/Proses.

## 1. Persiapan di Meta (WhatsApp Business Platform)

1. Buat aplikasi di Meta for Developers, tambahkan produk **WhatsApp**, daftarkan nomor
   pengirim resmi PLN dan verifikasi bisnis.
2. Buat **System User** di Business Manager, beri akses ke WhatsApp Business Account,
   lalu buat **token permanen** dengan izin `whatsapp_business_messaging`.
3. Catat **Phone Number ID** nomor pengirim.
4. Ajukan dua **message template** (kategori *Utility*, bahasa *Indonesian* `id`).
   Keduanya memakai 4 variabel dengan urutan yang sama:
   `{{1}}` perusahaan, `{{2}}` nomor registrasi, `{{3}}` jenis surat, `{{4}}` batas SLA.

   **`nodin_survey_pasar`** (contoh isi):
   ```
   Yth. Bapak/Ibu,
   Nota Dinas permintaan tanggapan survey pasar telah dikirim kepada Anda.
   Perusahaan: {{1}}
   No. Registrasi: {{2}} ({{3}})
   Mohon tanggapan paling lambat {{4}} (SLA 7 hari kalender).
   Terima kasih.
   ```

   **`reminder_nodin_survey_pasar`** (contoh isi):
   ```
   Pengingat: batas SLA tanggapan Nota Dinas survey pasar tinggal 3 hari.
   Perusahaan: {{1}}
   No. Registrasi: {{2}} ({{3}})
   Batas waktu: {{4}}.
   Mohon segera ditindaklanjuti. Terima kasih.
   ```
   Pesan hanya bisa dikirim setelah template berstatus **Approved**.

## 2. Pasang di Supabase

Di database (SQL Editor), jalankan berurutan:
1. `supabase/notifikasi_whatsapp.sql` — kolom nomor WA, tabel antrean, trigger.

Lalu dari komputer yang sudah memasang [Supabase CLI](https://supabase.com/docs/guides/cli):

```bash
supabase login
supabase link --project-ref <project-ref>
supabase secrets set \
  WA_ACCESS_TOKEN=<token permanen> \
  WA_PHONE_NUMBER_ID=<phone number id> \
  WA_TEMPLATE_NODIN=nodin_survey_pasar \
  WA_TEMPLATE_REMINDER=reminder_nodin_survey_pasar \
  WA_TEMPLATE_LANG=id \
  CRON_SECRET=<string acak panjang>
supabase functions deploy kirim-notifikasi-wa --no-verify-jwt
```

`--no-verify-jwt` diperlukan karena pg_cron memanggil tanpa JWT; fungsi memeriksa sendiri
pemanggilnya (header `x-cron-secret` **atau** JWT pengguna yang `public.is_admin()`).
Opsional: `WA_API_VERSION` (bawaan `v23.0`).

Terakhir, simpan `project_url` dan `wa_cron_secret` (nilai sama dengan `CRON_SECRET`) di
Vault, lalu jalankan `supabase/jadwal_notifikasi_wa.sql` (lihat petunjuk di file itu).

**Jangan** menaruh token WhatsApp, `CRON_SECRET`, atau `service_role` key di repositori.

## 3. Memantau

```sql
select id, pengajuan_id, jenis, status, dijadwalkan_pada, dikirim_pada, percobaan, keterangan
from public.notifikasi_wa order by id desc limit 50;
```

Status: `menunggu` → `mengirim` → `terkirim`; gagal dicoba ulang maksimal 3 kali (jeda 15
menit) lalu `gagal`; `dibatalkan` bila kondisi pengajuan tidak lagi memenuhi.
Status notifikasi juga tampil di detail pengajuan pada aplikasi.

## 4. Uji manual

```bash
curl -X POST https://<project-ref>.supabase.co/functions/v1/kirim-notifikasi-wa \
  -H "x-cron-secret: <CRON_SECRET>"
```
Jawaban: `{"terkirim":n,"gagal":n,"dibatalkan":n,"dilewati":n}`.
