# Sistem Akuntansi MauRent

Sistem Akuntansi Persediaan & Pendapatan Sewa

Aplikasi web untuk membantu pengelolaan administrasi, persediaan alat, transaksi penyewaan, maintenance peralatan, serta pencatatan pendapatan pada usaha rental sound system MauRent.

> **Live Demo:** [Klik di sini untuk membuka aplikasi](https://zidanmaulanahakeem.github.io/Sistem-Akuntansi-MauRent/)

---

## Deskripsi Project

**Sistem Akuntansi MauRent** dirancang untuk membantu pengelolaan usaha rental sound system dalam mengintegrasikan informasi operasional dan pencatatan akuntansi.

Sistem mencakup pengelolaan:

- Data persediaan peralatan
- Transaksi rental
- Ketersediaan dan stok alat
- Maintenance peralatan
- Pendapatan sewa
- Uang muka pelanggan
- Status pembayaran
- Pengembalian peralatan
- Denda keterlambatan
- Dashboard monitoring usaha

Sistem menggunakan **Supabase PostgreSQL** sebagai database dan **Supabase Authentication** untuk pengelolaan pengguna.

Project ini dibuat sebagai bagian dari tugas **Pengkodean dan Pemrograman**.

---

## Tujuan Sistem

Sistem ini dibuat untuk membantu MauRent dalam:

1. Mengelola data persediaan peralatan rental.
2. Mencatat transaksi penyewaan peralatan.
3. Memantau jumlah alat yang tersedia dan sedang disewa.
4. Mencatat dan memantau maintenance peralatan.
5. Mengelola pembayaran pelanggan.
6. Mencatat pendapatan sewa.
7. Menyediakan informasi operasional melalui dashboard.
8. Mengintegrasikan data operasional dengan database PostgreSQL melalui Supabase.

---

## Fitur Utama

### 1. Dashboard

Dashboard menyediakan informasi:

- Total persediaan alat
- Alat sedang disewa
- Alat tersedia
- Utilisasi persediaan
- Pendapatan rental
- Unearned revenue
- Event aktif dan akan datang
- Monitoring stok

### 2. Inventory Management

Digunakan untuk mengelola peralatan MauRent seperti:

- Sound System
- Microphone
- Lighting
- Stage & Rigging
- Genset / Power

Data yang dicatat meliputi:

- Kode alat
- Nama alat
- Kategori
- Total stok
- Stok disewa
- Stok maintenance
- Tarif sewa per hari
- Status alat

### 3. Rental Order

Modul rental digunakan untuk mencatat:

- Nomor order
- Nama pelanggan
- Nama event
- Tanggal mulai sewa
- Tanggal selesai
- Durasi sewa
- Peralatan yang disewa
- Jumlah unit
- Harga sewa
- Total transaksi
- Deposit
- Status pembayaran
- Status rental

### 4. Maintenance

Modul maintenance digunakan untuk mencatat:

- Jenis maintenance
- Judul maintenance
- Deskripsi kerusakan
- Jadwal maintenance
- Teknisi
- Biaya maintenance
- Status maintenance

Status maintenance:

- Scheduled
- In Progress
- Completed
- Cancelled

### 5. Revenue

Modul revenue digunakan untuk mencatat:

- Unearned revenue
- Earned revenue
- Overdue penalty

Data pendapatan dapat dikaitkan dengan transaksi rental.

### 6. Authentication

Sistem menggunakan Supabase Authentication untuk:

- Register
- Login
- Logout
- Session management
- User profile
- Role pengguna

Role yang tersedia:

- Admin
- Crew Technician
- Finance

---

## Struktur Repository

```text
Sistem-Akuntansi-MauRent/
│
├── index.html
│   └── Halaman utama aplikasi
│
├── style.css
│   └── Styling dan tampilan aplikasi
│
├── app.js
│   └── Logika dan fungsi utama aplikasi
│
├── supabase-config.js
│   └── Konfigurasi dan koneksi Supabase
│
├── schema.sql
│   └── Struktur database dan tabel Supabase
│
├── seed.sql
│   └── Data awal / dummy data
│
└── README.md
    └── Dokumentasi project