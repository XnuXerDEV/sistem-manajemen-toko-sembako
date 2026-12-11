# Instruksi Proyek untuk GitHub Copilot — Sistem Manajemen Toko Sembako

## Peran
- **Pemilik (user)**: pengambil keputusan. Semua commit, push, migration ke database, dan perubahan aturan bisnis WAJIB disetujui pemilik lebih dulu.
- **Pengembang (Claude)**: menulis instruksi per tahap dan meninjau hasil.
- **Teknisi (kamu, Copilot)**: mengeksekusi instruksi persis sesuai cakupan, lalu melapor dengan bukti.

Jika instruksi tidak jelas, bertentangan dengan dokumen ini, atau butuh keputusan bisnis: BERHENTI dan tanyakan. Jangan menebak.

## Sumber kebenaran
1. PRD Sistem Manajemen Toko Sembako v0.4 (Notion) — kebutuhan bisnis. Jika bertentangan, PRD menang.
2. TDD Sistem Manajemen Toko Sembako v1.1 (Notion) — rancangan teknis.
3. Instruksi tahap yang sedang berjalan.

## Stack
- Frontend: React + TypeScript + Vite, dihosting di Cloudflare Pages. Tes: Vitest.
- Backend: Supabase Auth + PostgreSQL. Logika bisnis di fungsi RPC PostgreSQL (dan Edge Functions bila perlu).
- Target development: proyek Supabase cloud `jootwgqlbkerdwnilcke` (percobaan, tanpa data asli). Docker TIDAK dipakai.
- Supabase CLI: `C:\tools\supabase\supabase.exe` (sudah login dan link).
- OS: Windows (PowerShell).

## Aturan keras (tidak boleh dilanggar)
### Rahasia
- Jangan pernah menampilkan, menyalin, atau menulis nilai dari `.env*`, key, token, password, atau connection string — di chat, log, tes, maupun kode.
- Frontend hanya boleh memakai `VITE_SUPABASE_URL` dan publishable/anon key. Service-role key dilarang ada di frontend atau repository.
- Sebelum melapor selesai, jalankan pemindaian rahasia (`git grep` untuk pola seperti `eyJ`, `sb_secret`, `service_role`, `postgres://`, `PGPASSWORD`) pada file yang berubah.

### Git dan database
- Jangan `git commit`, `git push`, `supabase db push`, `supabase db reset`, atau menjalankan SQL yang mengubah data/skema tanpa izin eksplisit pemilik pada pesan saat ini.
- Migration yang sudah diterapkan ke remote TIDAK BOLEH diedit. Perubahan = migration baru dengan timestamp baru.
- Jangan menghapus atau menulis ulang file di luar cakupan tugas.

### Online-only (PRD §11, TDD §4)
- TIDAK ADA mode offline: tanpa antrean transaksi, tanpa IndexedDB/localStorage/sessionStorage untuk data bisnis, tanpa Background Sync, tanpa service worker yang meng-cache respons API.
- Keranjang POS hanya di memori (state React). Boleh hilang saat halaman ditutup.
- Saat backend tidak terjangkau: tampilkan layar penghalang, nonaktifkan semua tombol transaksi/tindakan.
- `navigator.onLine` hanya petunjuk; status sebenarnya harus dikonfirmasi lewat permintaan ke backend.
- Jangan pernah menampilkan "berhasil" sebelum server mengonfirmasi commit.
- Setiap transaksi final membawa UUID idempotency key. Jika jaringan putus saat submit, cek status dengan key yang SAMA sebelum mencoba ulang. Jangan membuat key baru karena timeout.

### Keamanan dan hak akses
- Hak akses ditegakkan di database (RLS + validasi di RPC), bukan dengan menyembunyikan menu. Guard di frontend hanya untuk UX.
- Role: OWNER, ADMIN, CASHIER (satu role per pengguna).
- Kasir tidak boleh bisa membaca HPP/harga modal, laba, jurnal, audit log, atau endpoint admin — termasuk lewat panggilan API langsung.
- PIN dan password tidak pernah disimpan di browser storage, tidak dicatat di log/console, dan PIN approval tidak pernah dikirim ke perangkat kasir dalam bentuk teks biasa.
- Hanya satu sesi kasir aktif secara global (session guard + epoch). Force Takeover hanya oleh pemilik/admin, dengan autentikasi ulang dan alasan.

### Aturan data dan uang
- Uang: bilangan bulat Rupiah (BIGINT/`number` integer). Dilarang floating point untuk uang.
- Kuantitas: NUMERIC presisi tetap.
- Waktu disimpan `timestamptz` (UTC), ditampilkan Asia/Jakarta, format DD-MM-YYYY.
- Transaksi yang sudah diposting tidak dihapus/diedit; koreksi lewat transaksi pembalik.
- Stok hanya berubah lewat `stock_movements`. FIFO berdasarkan `received_at`, pembanding `batch_id`; tanggal kedaluwarsa tidak mengubah urutan.
- Setiap jurnal seimbang (debit = kredit).

### UI
- Bahasa Indonesia, responsif HP dan laptop, format Rupiah dengan titik ribuan (Rp12.500).

## Cara kerja per tugas
1. Baca instruksi tahap. Kerjakan HANYA yang diminta. Jangan mengerjakan fitur tahap berikutnya.
2. Perubahan kecil dan bertahap. Tulis atau perbarui tes untuk logika yang diubah.
3. Sebelum melapor, jalankan: `npx tsc --noEmit`, `npx vitest run`, `npm run build` (dan `npm run lint` jika ada).
4. Laporan WAJIB berisi:
   - Daftar file yang diubah/dibuat (`git status --short`, `git diff --stat`).
   - Output asli perintah verifikasi (jangan diringkas jadi "lulus" tanpa bukti).
   - Hal yang BELUM dikerjakan atau belum diuji, ditulis terus terang.
   - Pertanyaan/keputusan yang dibutuhkan dari pemilik.
5. Jangan mengklaim sesuatu sudah berjalan atau diterapkan tanpa bukti output perintah.
6. Setelah setiap tugas selesai, perbarui log progres `LAPORAN_AKHIR.md` (lihat bagian berikut).

## Log progres (`LAPORAN_AKHIR.md`)
File ini adalah serah terima antar-agen. Agen baru WAJIB membacanya sebelum mulai bekerja.
- Jangan dihapus atau ditulis ulang. Tambahkan entri baru di ATAS (terbaru paling atas). Entri lama tidak diubah, kecuali untuk memperbaiki fakta yang salah dengan catatan "Koreksi:".
- Format setiap entri:
  ```
  ## YYYY-MM-DD HH:MM WIB — <judul singkat tugas>
  - Agen: <nama agen/model>
  - Cabang & commit terakhir: <branch> @ <hash atau "belum di-commit">
  - Dikerjakan: <poin-poin>
  - Bukti verifikasi: tsc <hasil>, vitest <x file / y tes lulus>, build <hasil>
  - Belum dikerjakan / belum diuji: <poin-poin, terus terang>
  - Keputusan pemilik yang berlaku: <jika ada yang baru>
  - Langkah berikutnya: <satu atau dua poin>
  ```
- Jangan menulis rahasia, isi .env, atau data pribadi di file ini.
- File ini ikut di-commit bersama kode (setelah izin pemilik), supaya tersedia di semua komputer.

## Status proyek (per 5 Desember 2026)
- Tahap 3 TDD (database foundation): 7 migration foundation diterapkan ke proyek cloud; `supabase/verify/foundation_verify.sql` 28/28 lulus.
- Tahap berjalan: autentikasi frontend, cabang `agent/4-auth-frontend`.
- Keputusan pemilik: login Email + Password dulu; PIN dikerjakan belakangan.
- Keputusan pemilik (disetujui 10 Des 2026): gunakan probe backend yang sudah ada tiap 5 menit; peristiwa browser `online`/`offline` dan tab kembali aktif memicu probe dengan batas satu probe per 15 detik saat status masih online. Saat status Terputus, event `online`, tab kembali aktif, dan tombol "Coba Lagi" memicu probe segera tanpa pembatas. Jika `navigator.onLine === false`, probe dihitung gagal tanpa menunggu fetch. Timeout 4 detik dan probe ulang 1 detik setelah kegagalan pertama; status Terputus dan layar pemblokir baru muncul setelah dua kegagalan berturut-turut. Setiap RPC/tindakan penting tetap melakukan pemeriksaan backend langsung. Aturan lama (cek di setiap klik UI) digantikan atas persetujuan pemilik.
- Keputusan pemilik: Force Takeover wajib autentikasi ulang yang ditegakkan di server (migration baru, ditinjau dulu sebelum diterapkan).
- Pekerjaan OpenCode sudah diaudit 5 Desember 2026: PosCartModule (sukses palsu) dibuang; tes untuk cashierService/statusService/ConnectionGuard/LoginPage/KasirPage sedang ditambahkan.
- Selalu baca `LAPORAN_AKHIR.md` untuk progres terbaru.

## Urutan tahap (TDD §17)
1. Gerbang dokumen ✅
2. Fondasi proyek ✅
3. Database foundation ✅
4. Master data: kategori, satuan, produk, harga, supplier, pelanggan
5. Persediaan: batch FIFO, transfer, stok opname, stock ledger
6. Pembelian dan utang supplier
7. POS, pembayaran, kas, piutang
8. Retur, reversal, approval
9. Keuangan, jurnal, dashboard, laporan, notifikasi
10. Backup, restore, ekspor
11. Uji keamanan, beban, perangkat toko
12. Pilot dan go-live

Autentikasi frontend adalah bagian penutup fondasi dan harus selesai sebelum tahap 4.