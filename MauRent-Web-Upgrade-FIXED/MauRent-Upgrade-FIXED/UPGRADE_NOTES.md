# MauRent Web Upgrade — Dashboard Recovery

## Perubahan
- Mempertahankan dashboard operasional, KPI unit, grafik operasional, Product Rental Analytics, Revenue Ledger, dan laporan dari source yang diberikan.
- Jika tabel audit/pemetaan tanggal tidak dapat dibaca, dashboard keuangan tetap tampil dengan basis **as-issued** (tanggal jurnal/penerimaan asli).
- UI memberi peringatan dan detail sumber audit yang gagal; angka tidak diklaim sebagai basis as-adjusted.
- Jika jurnal inti gagal dimuat (`financialError`), bagian keuangan tetap ditahan; bagian operasional tetap berjalan.
- Tidak ada SQL/migration dijalankan, data Supabase diubah, atau deployment/push dilakukan.

## Cara memakai
1. Backup folder MauRent yang sedang digunakan.
2. Extract ZIP ini ke folder baru.
3. Pastikan `supabase-config.js` berisi URL dan anon key project Supabase milikmu (jangan gunakan service_role).
4. Jalankan `index.html` melalui Live Server. Uji login dan dashboard dengan role Admin/Finance.
5. Setelah lolos uji lokal, baru publikasikan file frontend ke GitHub Pages.

## Batas verifikasi
`app.js` lolos `node --check`. Paket belum diuji terhadap Supabase live, role Admin/Finance, RLS, atau alur transaksi end-to-end. Paket ini belum dipublikasikan ke GitHub Pages.
