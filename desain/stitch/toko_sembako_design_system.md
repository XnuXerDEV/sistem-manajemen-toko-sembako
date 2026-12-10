---
name: "Toko Sembako"
description: "Sistem kasir dan manajemen toko sembako yang tenang, modern, dan mudah dibaca untuk penggunaan satu tangan di ponsel maupun layar laptop."
---

## Overview

Toko Sembako dirancang sebagai sistem kasir (POS) dan manajemen toko internal untuk satu toko kelontong/sembako di Indonesia. Antarmuka mengutamakan ketenangan visual, keterbacaan tinggi di bawah pencahayaan toko yang bervariasi, dan kecepatan transaksi satu tangan pada layar ponsel 390px serta tata letak navigasi samping pada laptop.

Gaya desain memadukan **Minimalism** dan **Corporate / Modern** yang rapi tanpa elemen dekoratif yang mengganggu fokus kasir. Seluruh teks antarmuka menggunakan Bahasa Indonesia yang ringkas dan jelas.

## Colors

Palet warna menggunakan latar belakang putih gading lembut (*soft off-white*) pada mode terang dan abu-abu gelap netral pada mode gelap, dipadukan dengan satu warna aksen utama hijau kebiruan tua (*deep teal-green*). Warna status (hijau, kuning/amber, merah) hanya digunakan secara hemat untuk menyampaikan makna status stok, kedaluwarsa, atau validasi transaksi.

- **Primary (Deep Teal-Green):** Menandai aksi utama, tombol simpan transaksi, dan elemen aktif.
- **Surface & Containers:** Menggunakan tingkatan permukaan (*tonal layers*) untuk memisahkan daftar produk, panel keranjang, dan modal tanpa garis tepi yang ramai.
- **Status Colors:** Hijau (`success`) untuk tersedia/terhubung/berhasil, Amber (`warning`) untuk stok menipis atau harga di bawah modal, dan Merah (`error`) untuk stok habis, kedaluwarsa, atau gangguan koneksi.

```yaml
colors:
  light:
    primary: "#00514D"
    on-primary: "#FFFFFF"
    primary-container: "#0F6B66"
    on-primary-container: "#FFFFFF"
    secondary: "#486461"
    on-secondary: "#FFFFFF"
    secondary-container: "#CAE9E5"
    on-secondary-container: "#193533"
    success: "#146C2E"
    on-success: "#FFFFFF"
    success-container: "#D3F2D8"
    on-success-container: "#0A3817"
    warning: "#8C5000"
    on-warning: "#FFFFFF"
    warning-container: "#FFE8C2"
    on-warning-container: "#4A2800"
    error: "#BA1A1A"
    on-error: "#FFFFFF"
    error-container: "#FFDAD6"
    on-error-container: "#690005"
    background: "#F7FAF8"
    on-background: "#181C1C"
    surface: "#F7FAF8"
    surface-dim: "#D7DBD9"
    surface-bright: "#FFFFFF"
    surface-container-lowest: "#FFFFFF"
    surface-container-low: "#F1F4F3"
    surface-container: "#EBEEED"
    surface-container-high: "#E6E9E7"
    surface-container-highest: "#E0E3E2"
    on-surface: "#181C1C"
    surface-variant: "#DAE5E3"
    on-surface-variant: "#3F4947"
    outline: "#6F7978"
    outline-variant: "#BEC9C7"
    inverse-surface: "#2D3131"
    inverse-on-surface: "#EEF1F0"
    inverse-primary: "#87D4CE"
  dark:
    primary: "#87D4CE"
    on-primary: "#003734"
    primary-container: "#0F6B66"
    on-primary-container: "#E0F7F5"
    secondary: "#AFCCC9"
    on-secondary: "#193533"
    secondary-container: "#304C49"
    on-secondary-container: "#E0F2F0"
    success: "#7CDA8D"
    on-success: "#003912"
    success-container: "#0F5223"
    on-success-container: "#C8F7D0"
    warning: "#FFB951"
    on-warning: "#462A00"
    warning-container: "#653E00"
    on-warning-container: "#FFE8C2"
    error: "#FFB4AB"
    on-error: "#690005"
    error-container: "#93000A"
    on-error-container: "#FFDAD6"
    background: "#101414"
    on-background: "#E0E3E2"
    surface: "#101414"
    surface-dim: "#101414"
    surface-bright: "#363A39"
    surface-container-lowest: "#0B0F0E"
    surface-container-low: "#181C1C"
    surface-container: "#1C2020"
    surface-container-high: "#272B2A"
    surface-container-highest: "#323635"
    on-surface: "#E0E3E2"
    surface-variant: "#3F4947"
    on-surface-variant: "#BEC9C7"
    outline: "#889391"
    outline-variant: "#3F4947"
    inverse-surface: "#E0E3E2"
    inverse-on-surface: "#2D3131"
    inverse-primary: "#0C6A65"
```

## Typography

Sistem tipografi menggunakan **Inter** untuk seluruh teks antarmuka karena keterbacaan angka dan hurufnya yang bersih di layar kecil, serta **JetBrains Mono** untuk kode SKU dan input angka teknis bila diperlukan. Semua nilai mata uang, stok, dan waktu wajib menggunakan `tabular-nums` agar kolom angka selalu sejajar.

```yaml
typography:
  display-md:
    fontFamily: "Inter"
    fontSize: 36px
    fontWeight: 700
    lineHeight: 44px
    letterSpacing: -0.5px
  display-md-mobile:
    fontFamily: "Inter"
    fontSize: 28px
    fontWeight: 700
    lineHeight: 36px
    letterSpacing: -0.25px
  headline-lg:
    fontFamily: "Inter"
    fontSize: 24px
    fontWeight: 600
    lineHeight: 32px
    letterSpacing: -0.2px
  headline-md:
    fontFamily: "Inter"
    fontSize: 20px
    fontWeight: 600
    lineHeight: 28px
    letterSpacing: -0.1px
  title-lg:
    fontFamily: "Inter"
    fontSize: 18px
    fontWeight: 600
    lineHeight: 24px
    letterSpacing: 0px
  title-md:
    fontFamily: "Inter"
    fontSize: 16px
    fontWeight: 600
    lineHeight: 22px
    letterSpacing: 0px
  body-lg:
    fontFamily: "Inter"
    fontSize: 16px
    fontWeight: 400
    lineHeight: 24px
    letterSpacing: 0px
  body-md:
    fontFamily: "Inter"
    fontSize: 14px
    fontWeight: 400
    lineHeight: 20px
    letterSpacing: 0px
  label-lg:
    fontFamily: "Inter"
    fontSize: 14px
    fontWeight: 600
    lineHeight: 20px
    letterSpacing: 0px
  label-md:
    fontFamily: "Inter"
    fontSize: 12px
    fontWeight: 500
    lineHeight: 16px
    letterSpacing: 0.1px
  label-sm:
    fontFamily: "Inter"
    fontSize: 11px
    fontWeight: 500
    lineHeight: 16px
    letterSpacing: 0.2px
  mono-sm:
    fontFamily: "JetBrains Mono"
    fontSize: 12px
    fontWeight: 500
    lineHeight: 16px
    letterSpacing: 0px
```

## Layout & Spacing

Tata letak menggunakan **Fluid Grid** berfokus satu kolom pada ponsel (`390px`) dan beradaptasi menjadi tata letak dua panel dengan navigasi samping (*side navigation*) pada layar laptop (`>= 1024px`). Skala jarak berbasis kelipatan `4px` dan `8px`. Seluruh target sentuh interaktif (tombol, chip filter, stepper jumlah, dan item navigasi) memiliki tinggi minimal `44px` agar nyaman digunakan dengan satu tangan.

```yaml
spacing:
  xs: 4px
  sm: 8px
  md: 12px
  lg: 16px
  xl: 24px
  2xl: 32px
  3xl: 48px
```

## Elevation & Depth

Hierarki kedalaman dibangun menggunakan **Tonal Layers** (perbedaan tingkat warna permukaan dari `surface` ke `surface-container-lowest` dan `surface-container-low`) serta garis tepi tipis `outline-variant` dengan kontras rendah. Bayangan (*shadow*) hanya digunakan secara halus pada *bottom sheet* keranjang yang mengambang dan modal dialog agar tetap terasa ringan dan bersih.

## Shapes

Sudut membulat (*rounded corners*) terasa ramah namun tetap profesional dan terstruktur. Kartu produk dan panel menggunakan radius sedang (`12px`), tombol dan kolom input menggunakan radius standar (`8px`–`12px`), sedangkan *chip* filter dan lencana status menggunakan bentuk pil (`9999px`).

```yaml
rounded:
  sm: 6px
  DEFAULT: 8px
  md: 12px
  lg: 16px
  xl: 24px
  full: 9999px
```

## Motion & Micro-interaction

Animasi bersifat cepat, tegas, dan fungsional untuk mendukung kecepatan kasir. Perubahan status tombol dan chip terjadi instan (`100ms`), sedangkan *bottom sheet* keranjang dan modal PIN meluncur masuk dengan kurva deselerasi yang halus (`220ms`). Tidak ada animasi dekoratif yang berulang.

```yaml
motion:
  state-change:
    duration: 100ms
    delay: 0ms
    timingFunction: ease-out
  sheet-enter:
    duration: 220ms
    delay: 0ms
    timingFunction: cubic-bezier(0.2, 0, 0, 1)
  sheet-exit:
    duration: 150ms
    delay: 0ms
    timingFunction: cubic-bezier(0.3, 0, 1, 1)
```

## Voice & Content Strategy

- **Bahasa & Nada:** Seluruh antarmuka menggunakan Bahasa Indonesia yang sopan, lugas, dan mudah dipahami staf kasir tanpa istilah teknis bahasa Inggris yang tidak perlu.
- **Format Angka & Mata Uang:** Mata uang Rupiah ditulis tanpa spasi dan menggunakan pemisah ribuan titik, misalnya `Rp12.500`. Angka desimal untuk kuantitas menggunakan koma, misalnya `0,5 kg`.
- **Format Tanggal & Waktu:** Tanggal menggunakan format `DD-MM-YYYY` dan waktu menggunakan zona waktu `WIB` (contoh: `06-12-2026, 14:30 WIB`).
- **Label Aksi:** Gunakan kata kerja yang spesifik pada tombol, seperti `Simpan Transaksi`, `Buka Keranjang`, atau `Terapkan Diskon`.
- **Status Koneksi:** Aplikasi ini bersifat *online-only*. Status normal menampilkan `Terhubung`. Jika koneksi terputus, tampilkan layar pemblokir penuh: `"Sistem sedang tidak dapat digunakan. Periksa koneksi internet."` tanpa menjanjikan sinkronisasi luring.

## Components

Component implementations live as individual HTML sticker sheet files in
`components/`. Each file contains the canonical, styled HTML components with
`<!-- COMPONENT: name -->` comment markers. Read each file before use.

- **Button** → `@components/button.html` — `button-primary`, `button-icon`, `button-with-icon`
- **Card** → `@components/card.html` — `card-elevated`, `card-action`, `card-interactive`, `card-interactive-2`
- **Chip** → `@components/chip.html` — `chip-action`, `chip-input`, `chip-with-icon`
- **Modal** → `@components/modal.html` — `modal-standard`, `modal-alert`, `modal-drawer`
- **Searchbar** → `@components/searchbar.html` — `searchbar-standard`, `searchbar-with-suggestions`
