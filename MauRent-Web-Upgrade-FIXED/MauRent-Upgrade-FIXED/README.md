# Sistem Akuntansi MauRent

Sistem Akuntansi Persediaan & Pendapatan Sewa

Aplikasi web untuk membantu pengelolaan administrasi, persediaan alat, transaksi penyewaan, maintenance peralatan, serta pencatatan pendapatan pada usaha rental sound system MauRent.

> **Live Demo:** [Buka build GitHub Pages yang saat ini terpublikasi](https://zidanmaulanahakeem.github.io/Sistem-Akuntansi-MauRent/). Build publik tersebut belum otomatis berisi perubahan lokal terbaru.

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

## Database Migration

`schema.sql` adalah skema awal untuk instalasi baru. Untuk database yang sudah berisi data, jangan menjalankan ulang skema awal sebagai pengganti migrasi. Sebelum mengaktifkan hardening operasional:

1. Buat dan uji backup/restore database Supabase.
2. Pastikan setidaknya satu akun administrator yang valid sudah tercatat di `users_profile`.
3. Tinjau semua akun `admin`/`finance` lama—role dapat dipilih sendiri pada versi terdahulu—dan pastikan hanya akun berwenang yang mempertahankan role tersebut.
4. Jalankan `supabase/migrations/20261027080000_harden_core_operations.sql` melalui Supabase SQL Editor.
5. Setelah hardening migration berhasil dan diuji di staging, jalankan `supabase/migrations/20261027090000_accounting_reports.sql`.
6. Jalankan `supabase/migrations/20261103080000_sync_operational_ledgers.sql` untuk menyinkronkan Revenue Ledger dan biaya maintenance ke jurnal.
7. Jalankan `supabase/migrations/20261104090000_rental_payments.sql` untuk menambahkan pembayaran pelunasan per rental.
8. Jalankan `supabase/migrations/20261104120000_rental_order_cancel_and_test_delete.sql` untuk audit log, pembatalan booking tanpa dampak finansial, dan hard-delete yang dibatasi khusus untuk salah input/data percobaan.
9. Jalankan `supabase/migrations/20261104130000_maintenance_cancel_and_test_delete.sql` untuk pembatalan maintenance dengan audit dan hard-delete tiket salah input yang dibatasi untuk Admin.
10. Jalankan `supabase/migrations/20261104140000_rental_advance_refunds.sql` untuk mencatat refund aktual DP saat membatalkan booking yang belum dimulai.
11. Jalankan `supabase/migrations/20261104150000_rental_delete_integrity_repair.sql` untuk memperbaiki verifikasi pembayaran/audit, memberi klasifikasi pembayaran percobaan yang diaudit, dan memblokir penghapusan jurnal kas/refund/DP aktual. Migration ini bergantung pada migration sampai `20261104140000`.
12. Jalankan `supabase/migrations/20261104160000_rental_test_deposit_hard_delete.sql` untuk hard delete atomik order percobaan yang memiliki DP simulasi setelah source record dan jurnal Kas/Bank–Uang Muka cocok tepat. DP/refund/pembayaran aktual tetap tidak dapat dihapus.
13. Setelah semua migration berhasil, buka **Supabase Dashboard → Settings → API → Reload schema cache**, lalu muat ulang aplikasi dan uji menggunakan order percobaan tanpa pergerakan kas aktual.
14. Uji login dan izin tiap role sebelum membuka aplikasi untuk operasional.

Migration pembayaran `20261104090000_rental_payments.sql` memerlukan tabel dan RPC akuntansi dari migration `20261027080000_harden_core_operations.sql` serta `20261027090000_accounting_reports.sql`. Jalankan migration satu per satu dan pastikan masing-masing selesai dengan `COMMIT` sebelum melanjutkan. Perbaikan syntax pada definisi trigger `sync_completed_rental_payment_status()` sudah disertakan di file migration tersebut; bila percobaan sebelumnya gagal saat membuat fungsi, transaksi migration membatalkan pembuatan tabel `rental_payments` juga. Jangan hanya reload schema cache setelah migration gagal. Setelah pembayaran berhasil dibuat, urutan lanjutnya adalah `20261104120000_rental_order_cancel_and_test_delete.sql`, `20261104140000_rental_advance_refunds.sql`, dan `20261104150000_rental_delete_integrity_repair.sql`, kemudian migration `20261104160000_rental_test_deposit_hard_delete.sql`. Migration maintenance `20261104130000_maintenance_cancel_and_test_delete.sql` juga dijalankan setelah hardening dan accounting; fitur tersebut terpisah dari pembuatan tabel pembayaran.

Jika tabel pembayaran, refund, jurnal, atau audit belum dapat diverifikasi, detail teknis schema disembunyikan. Tombol hard delete tetap dapat dibuka untuk menampilkan status perlindungan dan mencoba verifikasi ulang, tetapi proses penghapusan tetap diblokir. Ini tidak membuat tabel maupun melewati validasi. Terapkan migration yang belum tersedia, reload schema cache bila migration berhasil, lalu muat ulang aplikasi untuk mengaktifkan konfirmasi penghapusan setelah verifikasi berhasil.

Migration hardening tidak menghapus transaksi lama. Migration accounting menambahkan chart of accounts, periode, dan jurnal seimbang serta mem-posting transaksi baru pasca-migration: penerimaan DP ke Kas/Bank dan Uang Muka, dan rental selesai ke Uang Muka/Piutang dan Pendapatan Sewa. Migration sinkronisasi menambahkan baris Revenue Ledger untuk sisa nilai rental yang belum tertutup DP, serta mem-posting biaya tiket maintenance sebagai Beban Maintenance dan Utang Maintenance ketika tiket selesai. Migration pembayaran menambahkan pencatatan pembayaran satu-rental-per-transaksi; hanya Admin/Finance yang dapat mencatat pembayaran pada rental selesai, dibatasi oleh sisa piutang yang berasal dari jurnal penyelesaian, dan setiap transaksi otomatis mem-posting debit Kas/Bank serta kredit Piutang secara atomik. Migration cancel/delete menambahkan `rental_order_audit_log` yang tidak memiliki foreign key ke order agar jejak penghapusan tetap bertahan. Pembatalan lunak hanya diizinkan untuk booking tanpa DP, payment, Revenue Ledger, atau jurnal. Hard delete Admin menghapus order salah input/data percobaan beserta detail, pembayaran, revenue, serta hanya jurnal sumber yang dapat ditelusuri langsung ke order tersebut; sebelum itu seluruh jurnal terkait harus dikenali. Proses menolak jurnal manual/sumber yang tidak dikenal, mewajibkan alasan, ketik ulang nomor order, dan konfirmasi bahwa tidak ada pergerakan kas aktual/laporan resmi yang telah diterbitkan; rental aktif juga memerlukan konfirmasi fisik bahwa alat sudah kembali. Migration maintenance menambahkan `maintenance_audit_log`, membatasi pembatalan ter-audit pada tiket scheduled/in-progress, dan menyediakan hard delete Admin atas tiket salah input. Hard delete hanya menghapus jurnal `maintenance_completion` yang langsung bersumber dari tiket tersebut, detail stok tiket aktif, dan tiket; master inventory serta maintenance lainnya dipertahankan. Hard delete memerlukan pernyataan tidak ada biaya/utang atau pergerakan kas aktual serta laporan resmi yang telah diterbitkan. Tiket selesai yang dibatalkan tidak tersedia sebagai aksi biasa karena biaya dan kondisi alat perlu proses koreksi tersendiri. Transaksi aktual, penerimaan/refund kas nyata, dan laporan resmi tidak boleh di-hard-delete; lakukan koreksi/reversal yang sesuai. Audit migrasi secara manual dan backup database terlebih dahulu. Pembayaran parsial diperbolehkan, tanggal pembayaran tidak boleh mendahului tanggal penyelesaian rental, dan kunci idempotensi mencegah pencatatan ganda saat request diulang. Nominal biaya maintenance menjadi biaya aktual pada saat tiket selesai; pembayaran utang maintenance belum dicatat. Transaksi historis sengaja tidak di-backfill karena belum diverifikasi; rekonsiliasi saldo awal wajib sebelum laporan dipakai resmi. Denda dicatat sebagai Piutang dan Pendapatan Denda setelah check-in. Laporan keuangan dan KPI finansial dashboard dihitung dari jurnal, sedangkan Revenue Ledger menampilkan pengakuan pendapatan dan daftar penerimaan pembayaran secara terpisah.

Refund DP hanya tersedia untuk booking yang belum dimulai melalui migration refund. Refund pembayaran pelunasan pada rental aktif/selesai belum tersedia; jangan menghapus atau membatalkan transaksi kas aktual tersebut sebelum alur koreksi/reversal disepakati dan tersedia.

Koreksi atas keterangan migration maintenance pada paragraf sebelumnya: tiket `scheduled`, `in_progress`, maupun `completed` dapat dibatalkan melalui RPC khusus dan tercatat pada audit log. Membatalkan tiket selesai tidak membalik jurnal biaya; biaya yang telah terjadi tetap dipertahankan. Jika biaya/utang atau kondisi alat perlu dikoreksi, lakukan rekonsiliasi akuntansi/operasional terpisah.

Migration refund menambahkan tabel `rental_order_refunds` dan RPC atomik `cancel_booked_rental_order`. Fitur ini hanya membatalkan booking sebelum rental dimulai; refund aktual mengurangi Uang Muka Sewa dan Kas/Bank, sedangkan DP yang tidak dikembalikan tetap menjadi liabilitas dan tidak otomatis diakui sebagai pendapatan. Pembayaran pelunasan, rental aktif, dan rental selesai tidak ditangani oleh alur ini dan memerlukan koreksi akuntansi tersendiri.

Migration perbaikan hard delete menandai pembayaran pelunasan sebagai aktual secara default. Hanya Admin dapat memilih pembayaran tertentu dan mengklasifikasikannya sebagai percobaan melalui konfirmasi terpisah; proses atomik ini menghapus jurnal penerimaan yang cocok, menyesuaikan status piutang, dan menyimpan audit klasifikasi. Jurnal Kas/Bank aktual, pembayaran yang belum diklasifikasikan sebagai percobaan, DP, dan refund aktual tidak dapat dihapus lewat hard delete; database menolaknya meskipun pengguna mencentang konfirmasi. Audit log tetap dibatasi read-only bagi pengguna aplikasi dan setiap penulisan dilakukan melalui RPC berizin.

Migration `20261104160000_rental_test_deposit_hard_delete.sql` menambahkan perlakuan terpisah untuk DP yang secara tegas dikonfirmasi Admin sebagai data simulasi tanpa penerimaan aktual. RPC hard delete memeriksa bahwa nilai DP cocok dengan revenue source dan setiap jurnal sumbernya tepat terdiri dari debit Kas/Bank dan kredit Uang Muka sejumlah DP sebelum menandai sumber sebagai test dan menghapus hanya jurnal terkait dalam transaksi yang sama. Ringkasan DP yang diklasifikasikan disimpan pada audit hard delete. Pembayaran pelunasan aktual/tidak terklasifikasi, refund, jurnal tak dikenal, DP yang tidak cocok dengan sumbernya, atau transaksi kas aktual tetap diblokir. Klasifikasi DP dan penghapusan berlangsung atomik; tidak ada keadaan perantara yang menghilangkan jurnal penerimaan tetapi membiarkan jurnal completion tetap terposting.

Jika pembayaran, refund, jurnal, atau audit belum dapat diverifikasi, jangan melewati validasi. Pastikan migration pembayaran `20261104090000`, audit/delete `20261104120000`, refund `20261104140000`, dan perbaikan `20261104150000` sudah dijalankan berurutan pada project yang benar, kemudian reload schema cache. Aplikasi menyembunyikan detail schema dari halaman, tetapi tetap memblokir hard delete sampai tabel serta RPC dapat diakses.

Jika Supabase mengembalikan `Could not find the function public.list_rental_order_items_financial` (atau RPC finansial terkait), pastikan migration hardening di atas berhasil diterapkan pada project yang dipakai aplikasi. Setelah itu buka **Supabase Dashboard → Settings → API → Reload schema cache**, lalu gunakan tombol **Coba Lagi** di aplikasi. Dashboard operasional tetap dapat dibuka bila view operasional tersedia, tetapi KPI dan laporan finansial sengaja ditahan sampai RPC finansial dapat dipanggil; jangan menggantinya dengan query tabel yang dapat membocorkan nominal ke role Crew.

Jika migration berhenti dengan `Unexpected RLS policy users_profile.profile_select`, gunakan versi migration hardening terbaru di repository yang mengizinkan policy `profile_select` yang lama untuk diganti oleh policy role-aware. Karena migrasi berjalan di dalam transaksi, kegagalan ini membatalkan perubahan migrasi tersebut. Jalankan ulang seluruh isi file yang telah diperbarui setelah meninjau backup dan role akun.

Laporan keuangan menampilkan Laba Rugi, Neraca, Kas/Bank (perubahan saldo akun kas, belum klasifikasi arus kas formal), Neraca Saldo, dan Jurnal Umum yang dihitung dari jurnal terposting. Dashboard pendapatan, penerimaan kas, saldo piutang, dan beban maintenance juga bersumber dari jurnal tersebut. Saat rental baru selesai, satu jurnal pengakuan pendapatan diposting secara atomik, DP eligible disinkronkan menjadi earned, dan saldo piutang rental ditambahkan ke Revenue Ledger tanpa menghitung DP dua kali. Pembayaran rental selesai mengurangi saldo piutang dan menambah kas/bank, tetapi tidak mengakui pendapatan untuk kedua kalinya. Biaya maintenance diposting saat tiket selesai. Rental historis tanpa jurnal penyelesaian, atau uang muka melebihi nilai rental, perlu direkonsiliasi terlebih dahulu dan tidak dapat diakui lewat tombol manual. Periode yang tidak ada atau ditutup menolak posting. Jangan menyatakan integrasi produksi aktif sampai seluruh migration berhasil diterapkan dan tes database/RLS lulus.

### Role access setelah migration

| Role | Hak akses |
|---|---|
| Admin | Kelola inventory, baca seluruh modul, booking/check-in, maintenance, dan Revenue Ledger. |
| Finance | Baca seluruh modul, membuat/mengelola booking, dan membaca/mengakui revenue; inventory dan maintenance hanya baca. |
| Crew Technician | Baca inventory operasional tanpa tarif, rental operasional tanpa total/DP, dan maintenance; membuat booking tanpa mencatat nominal DP, mulai/check-in/cancel booking, dan mengelola maintenance; tidak dapat membaca nominal rental/revenue melalui API finansial atau mencatat DP/denda. Klaim kerusakan operasional tetap dicatat saat check-in. |

Registrasi publik hanya membuat akun `crew_technician`. Penetapan Admin/Finance dilakukan oleh administrator tepercaya melalui Supabase; role yang dikirim dari browser tidak dipercaya database.
Mode Demo menyimpan data di browser dan bukan batas keamanan; gunakan Supabase dengan migration yang telah diterapkan untuk kontrol akses operasional.
Untuk membuka demo tanpa koneksi Supabase pada source lokal, jalankan Live Server dari folder project lalu tambahkan `?demo=1` ke URL. Perubahan mode tersebut baru tersedia pada URL publik setelah file terbaru diterbitkan.

Untuk memeriksa role lama sebelum migration, jalankan query baca-saja berikut di SQL Editor dan verifikasi setiap akun dengan pemilik sistem:

```sql
select id, full_name, role, created_at
from public.users_profile
where role in ('admin', 'finance')
order by created_at;
```

Setelah akun pengguna yang sah sudah terdaftar, administrator tepercaya dapat menetapkan role berdasarkan `id` yang telah diverifikasi di Supabase Auth. Jangan memberikan role istimewa berdasarkan permintaan browser atau email yang belum diverifikasi.

### Verifikasi minimum setelah migration

- Buat booking dengan satu atau lebih item; pastikan harga/durasi dihitung dari tarif database dan DP tersimpan satu kali sebagai unearned revenue.
- Uji ketersediaan saat ada rental aktif dan booking lain yang tanggalnya tumpang tindih; stok rental aktif harus dihitung satu kali melalui `rented_stock`, sedangkan reservasi booking yang tumpang tindih tetap ikut diperhitungkan.
- Coba booking tumpang tindih melebihi stok; operasi harus gagal tanpa menyisakan order/item/revenue.
- Kirim ulang request booking dengan idempotency key yang sama; hanya satu order yang boleh tersimpan.
- Selesaikan rental baru dengan DP; pastikan jurnal pendapatan seimbang terposting satu kali, DP eligible tersinkron menjadi earned dengan tanggal pengakuan terpisah, tanggal transaksi DP tetap, saldo uang muka dashboard berkurang, dan earned revenue bertambah. Pengakuan manual sebelum rental selesai harus ditolak.
- Catat pembayaran parsial untuk rental selesai; pastikan saldo piutang turun, kas/bank bertambah, status berubah menjadi dibayar sebagian, dan pendapatan sewa tidak bertambah lagi. Lanjutkan sampai lunas dan pastikan pembayaran yang melebihi saldo, tanggal sebelum penyelesaian, role Crew, periode tertutup, dan idempotensi ganda ditolak/ditangani benar.
- Coba pengakuan manual pada rental historis tanpa jurnal penyelesaian atau dengan total DP melebihi nilai rental; sistem harus meminta rekonsiliasi dan tidak mengubah status.
- Uji Mulai Rental, check-in, pembatalan booking, denda, dan klaim kerusakan; pastikan stok/order/revenue berubah atomik.
- Ubah maintenance `scheduled → in_progress → scheduled/cancelled/completed`; pastikan stok maintenance selalu konsisten.
- Uji ketiga role dengan akun terpisah, termasuk akses langsung ke Supabase API; jangan hanya mengandalkan tombol UI.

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

Dashboard menyediakan filter tanggal (hari ini, minggu ini, bulan ini, tahun ini, 12 bulan terakhir, dan rentang khusus) dengan default 12 bulan terakhir. Analitik memakai periode yang dipilih; posisi stok tetap menggambarkan kondisi saat ini. Dashboard menyediakan informasi:

- Total persediaan alat
- Alat sedang disewa
- Alat tersedia
- Utilisasi persediaan
- Transaksi rental valid dan nama pelanggan unik dari pesanan
- Pendapatan sewa diakui dan penerimaan kas/Bank dari jurnal (Admin/Finance)
- Saldo piutang dari akun jurnal dan biaya maintenance terposting (Admin/Finance)
- Grafik bulanan pendapatan, penerimaan kas, pelanggan aktif, serta alokasi pendapatan kategori
- Rental mendatang/terbaru, nilai sisa pesanan yang belum lunas, dan maintenance terbuka
- Monitoring stok terkini

Grafik pelanggan menggunakan nama bebas pada rental sebagai identitas sementara. Pembayaran pelunasan dicatat terpisah per rental selesai dan tersambung ke jurnal, tetapi sistem belum memiliki profil pelanggan, tanggal jatuh tempo, refund, maupun piutang aging. Ringkasan sisa kontrak pada dashboard tidak menggantikan saldo piutang akuntansi.

Grafik menggunakan Chart.js 4 dari CDN. Logo terbitan disimpan di `assets/maurent-logo.png` dan digunakan juga sebagai favicon. Jika CDN tidak tersedia, angka operasional tetap ditampilkan dan aplikasi memberi keterangan bahwa grafik tidak dapat dimuat.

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

Revenue Ledger menampilkan:

- Unearned revenue
- Earned revenue
- Overdue penalty
- Pembayaran parsial/pelunasan untuk satu rental yang telah selesai, termasuk metode dan referensi pembayaran

Setiap pembayaran terhubung ke tepat satu order; beberapa pembayaran parsial diperbolehkan untuk order yang sama. Pelunasan mengurangi piutang dan menambah kas/bank dari jurnal, bukan menambah pendapatan sewa lagi. Revenue Ledger menampilkan penerimaan pembayaran terpisah dari pengakuan pendapatan; perubahan tersinkron ke dashboard dan laporan setelah data dimuat ulang. Riwayat dan kontrol pembayaran hanya tersedia untuk Admin/Finance.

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