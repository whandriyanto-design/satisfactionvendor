// Logika murni (tanpa akses jaringan/database) agar mudah diuji.

export const FORMAT_NOMOR_WA = /^62[0-9]{8,13}$/;

// Ubah input nomor (0812..., +62 812-..., 62812...) menjadi format 62xxxxxxxxxx.
// Mengembalikan null bila tidak valid. Fungsi yang sama dipakai di index.html.
export function normalisasiNomorWa(input: string | null | undefined): string | null {
  let n = String(input ?? "").replace(/[\s\-().]/g, "");
  if (n.startsWith("+")) n = n.slice(1);
  if (n.startsWith("0")) n = "62" + n.slice(1);
  else if (n.startsWith("8")) n = "62" + n;
  return FORMAT_NOMOR_WA.test(n) ? n : null;
}

// Tanggal & jam dalam WIB, mis. "22 Desember 2026 14.30 WIB"
export function formatBatasWib(iso: string): string {
  const d = new Date(iso);
  const tanggal = new Intl.DateTimeFormat("id-ID", {
    timeZone: "Asia/Jakarta", day: "numeric", month: "long", year: "numeric",
  }).format(d);
  const jam = new Intl.DateTimeFormat("id-ID", {
    timeZone: "Asia/Jakarta", hour: "2-digit", minute: "2-digit", hour12: false,
  }).format(d);
  return `${tanggal} ${jam} WIB`;
}

// Parameter template WhatsApp tidak boleh berisi baris baru/tab atau >4 spasi berurutan.
export function bersihkanParameter(teks: unknown): string {
  const t = String(teks ?? "").replace(/\s+/g, " ").trim();
  return (t || "-").slice(0, 200);
}

export interface DataPengajuan {
  statuses: string[] | null;
  nomor_wa_penerima: string | null;
}

// Alasan pesan tidak dikirim lagi (null = boleh dikirim).
export function alasanBatal(jenis: string, pg: DataPengajuan | null): string | null {
  if (!pg) return "Pengajuan sudah dihapus";
  const st = Array.isArray(pg.statuses) ? pg.statuses : [];
  if (st[1] !== "selesai") return "Fase 2 tidak lagi berstatus selesai";
  if (jenis === "reminder" && st[2] === "selesai") return "Fase 3 sudah selesai";
  if (!pg.nomor_wa_penerima || !FORMAT_NOMOR_WA.test(pg.nomor_wa_penerima)) {
    return "Nomor WhatsApp penerima kosong / tidak valid";
  }
  return null;
}

export interface IsiTemplate {
  perusahaan: string;
  nomorRegistrasi: string;
  jenisSurat: string;
  batasSla: string; // ISO
}

// Body pesan template WhatsApp Cloud API. Kedua template memakai 4 parameter
// berurutan: {{1}} perusahaan, {{2}} nomor registrasi, {{3}} jenis surat, {{4}} batas SLA.
export function bodyPesan(nomorTujuan: string, namaTemplate: string, bahasa: string, isi: IsiTemplate) {
  const parameter = [isi.perusahaan, isi.nomorRegistrasi, isi.jenisSurat, formatBatasWib(isi.batasSla)]
    .map((t) => ({ type: "text", text: bersihkanParameter(t) }));
  return {
    messaging_product: "whatsapp",
    to: nomorTujuan,
    type: "template",
    template: {
      name: namaTemplate,
      language: { code: bahasa },
      components: [{ type: "body", parameters: parameter }],
    },
  };
}

export const MAKS_PERCOBAAN = 3;
export const JEDA_ULANG_MENIT = 15;
