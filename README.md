# Sistem Manajemen Toko Sembako

Aplikasi internal berbasis web untuk operasional toko sembako.

## Status proyek

Tahap saat ini: **fondasi frontend**.

- React + TypeScript + Vite.
- Arsitektur modular monolith.
- Backend Supabase belum dihubungkan.
- Belum ada fitur transaksi atau data operasional.
- Sistem dirancang online-only sesuai PRD dan TDD proyek.

## Persyaratan pengembangan

- Node.js 22.12.0 atau lebih baru.
- npm.

## Menjalankan proyek

1. Salin repository ke komputer.
2. Buka terminal pada folder proyek.
3. Jalankan:

```bash
npm install
npm run dev
```

4. Buka alamat lokal yang ditampilkan Vite pada terminal.

## Pemeriksaan kode

```bash
npm run typecheck
npm run build
```

## Struktur direktori

```text
src/
  components/   Komponen antarmuka bersama
  modules/      Modul bisnis aplikasi
  pages/        Halaman aplikasi
  services/     Integrasi backend dan layanan
  utils/        Fungsi utilitas
supabase/
  migrations/   Perubahan skema database
  functions/    Supabase Edge Functions
  tests/        Pengujian database dan fungsi
public/         Aset statis
```

## Konfigurasi Supabase

Belum ada proyek Supabase yang dihubungkan. Setelah lingkungan development disiapkan, salin `.env.example` menjadi `.env.local` dan isi URL serta anon/publishable key dari proyek Supabase yang benar.

Jangan pernah memasukkan `service_role` key, password database, token, atau secret ke frontend maupun repository.

## Dokumen acuan

- PRD Sistem Manajemen Toko Sembako v0.4
- TDD Sistem Manajemen Toko Sembako v1.1

Dokumen kebutuhan dan rancangan teknis menjadi acuan utama implementasi.
