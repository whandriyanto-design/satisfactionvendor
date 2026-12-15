// Edge Function: kirim-notifikasi-wa
// Mengirim pesan WhatsApp (WhatsApp Business Cloud API, resmi dari Meta) yang
// sudah jatuh tempo di tabel public.notifikasi_wa.
//
// Dipanggil oleh:
//   - pg_cron tiap 10 menit, dengan header x-cron-secret (supabase/jadwal_notifikasi_wa.sql)
//   - browser admin tepat setelah fase 2 diselesaikan (Authorization: Bearer <JWT admin>)
// Fungsi ini hanya mengirim pesan yang SUDAH jatuh tempo, jadi aman dipanggil berulang.
//
// Secret (supabase secrets set ...), lihat README.md di folder ini:
//   WA_ACCESS_TOKEN, WA_PHONE_NUMBER_ID, WA_TEMPLATE_NODIN, WA_TEMPLATE_REMINDER,
//   WA_TEMPLATE_LANG (default "id"), WA_API_VERSION (default "v23.0"), CRON_SECRET
// SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY disediakan otomatis oleh Supabase.

import { createClient } from "npm:@supabase/supabase-js@2";
import { alasanBatal, bodyPesan, JEDA_ULANG_MENIT, MAKS_PERCOBAAN } from "./logika.ts";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-cron-secret",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function jawab(status: number, isi: unknown) {
  return new Response(JSON.stringify(isi), { status, headers: { ...CORS, "Content-Type": "application/json" } });
}

function samaPersis(a: string, b: string) {
  if (!a || !b || a.length !== b.length) return false;
  let beda = 0;
  for (let i = 0; i < a.length; i++) beda |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return beda === 0;
}

const env = (k: string, bawaan = "") => Deno.env.get(k) ?? bawaan;

// Pemanggil sah: pg_cron (secret) atau pengguna login yang admin (dicek lewat public.is_admin()).
async function pemanggilSah(req: Request): Promise<boolean> {
  if (samaPersis(req.headers.get("x-cron-secret") ?? "", env("CRON_SECRET"))) return true;
  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return false;
  const klienPengguna = createClient(env("SUPABASE_URL"), env("SUPABASE_ANON_KEY"), {
    global: { headers: { Authorization: auth } },
    auth: { persistSession: false },
  });
  const { data, error } = await klienPengguna.rpc("is_admin");
  return !error && data === true;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return jawab(405, { error: "Gunakan POST" });
  if (!(await pemanggilSah(req))) return jawab(401, { error: "Tidak diizinkan" });

  const token = env("WA_ACCESS_TOKEN");
  const phoneId = env("WA_PHONE_NUMBER_ID");
  const template = { nodin: env("WA_TEMPLATE_NODIN"), reminder: env("WA_TEMPLATE_REMINDER") };
  const bahasa = env("WA_TEMPLATE_LANG", "id");
  const versi = env("WA_API_VERSION", "v23.0");
  if (!token || !phoneId || !template.nodin || !template.reminder) {
    return jawab(500, { error: "Secret WhatsApp belum lengkap" });
  }

  const db = createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"), { auth: { persistSession: false } });

  const { data: antrean, error: errAntre } = await db
    .from("notifikasi_wa")
    .select("id, pengajuan_id, jenis, batas_sla, percobaan")
    .eq("status", "menunggu")
    .lte("dijadwalkan_pada", new Date().toISOString())
    .order("dijadwalkan_pada")
    .limit(50);
  if (errAntre) return jawab(500, { error: errAntre.message });

  const hasil = { terkirim: 0, gagal: 0, dibatalkan: 0, dilewati: 0 };

  for (const n of antrean ?? []) {
    // Klaim baris agar tidak terkirim dua kali bila fungsi dipanggil bersamaan
    const percobaan = (n.percobaan ?? 0) + 1;
    const { data: klaim } = await db.from("notifikasi_wa")
      .update({ status: "mengirim", percobaan })
      .eq("id", n.id).eq("status", "menunggu").select("id");
    if (!klaim?.length) { hasil.dilewati++; continue; }

    const { data: pg } = await db.from("pengajuan")
      .select("id, perusahaan_id, nomor_registrasi, jenis_surat, statuses, nomor_wa_penerima")
      .eq("id", n.pengajuan_id).maybeSingle();

    const alasan = alasanBatal(n.jenis, pg);
    if (alasan) {
      await db.from("notifikasi_wa").update({ status: "dibatalkan", keterangan: alasan }).eq("id", n.id);
      hasil.dibatalkan++;
      continue;
    }

    const { data: prs } = await db.from("perusahaan").select("nama").eq("id", pg!.perusahaan_id).maybeSingle();
    const body = bodyPesan(pg!.nomor_wa_penerima!, template[n.jenis as "nodin" | "reminder"], bahasa, {
      perusahaan: prs?.nama ?? "-",
      nomorRegistrasi: pg!.nomor_registrasi,
      jenisSurat: pg!.jenis_surat,
      batasSla: n.batas_sla,
    });

    let galat = "";
    let messageId: string | null = null;
    try {
      const res = await fetch(`https://graph.facebook.com/${versi}/${phoneId}/messages`, {
        method: "POST",
        headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify(body),
      });
      const json = await res.json().catch(() => ({}));
      if (res.ok) messageId = json?.messages?.[0]?.id ?? null;
      else galat = `HTTP ${res.status}: ${json?.error?.message ?? "tanpa pesan"}`;
    } catch (e) {
      galat = `Jaringan: ${(e as Error).message}`;
    }

    if (!galat) {
      await db.from("notifikasi_wa").update({
        status: "terkirim", dikirim_pada: new Date().toISOString(),
        nomor_tujuan: pg!.nomor_wa_penerima, wa_message_id: messageId, keterangan: null,
      }).eq("id", n.id);
      hasil.terkirim++;
    } else if (percobaan < MAKS_PERCOBAAN) {
      // Coba lagi pada putaran berikutnya
      await db.from("notifikasi_wa").update({
        status: "menunggu", keterangan: galat, nomor_tujuan: pg!.nomor_wa_penerima,
        dijadwalkan_pada: new Date(Date.now() + JEDA_ULANG_MENIT * 60000).toISOString(),
      }).eq("id", n.id);
      hasil.gagal++;
    } else {
      await db.from("notifikasi_wa").update({
        status: "gagal", keterangan: galat, nomor_tujuan: pg!.nomor_wa_penerima,
      }).eq("id", n.id);
      hasil.gagal++;
    }
  }

  return jawab(200, hasil);
});
