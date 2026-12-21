# MauRent — Catatan Pemindahan Project

## Isi paket
- Frontend: `index.html`, `app.js`, `style.css`, `light-theme.css`
- Supabase client/data layer: `supabase-config.js`
- Schema awal: `schema.sql`
- Migration dan audit SQL: `supabase/migrations/`, `supabase/audits/`
- Logo: `assets/maurent-logo.png`
- Dokumentasi: `README.md`, `FEATURE_PRESERVATION_MATRIX.md`

## Catatan penting sebelum digunakan
1. Paket ini disusun dari file yang tersedia di percakapan. Cocokkan dengan folder kerja lokal/backup sebelum mengganti project asli.
2. Frontend saat ini menyebut migration `20261104170000` dan `20261104180000` pada pesan error hard-delete, tetapi kedua file tersebut tidak ada dalam migration ZIP yang diterima. Jangan membuat atau menjalankannya berdasarkan pesan error saja.
3. Migration yang tersedia berakhir pada `20261104160000_rental_test_deposit_hard_delete.sql`.
4. Tidak ada migration yang dijalankan, tidak ada perubahan database production, dan tidak ada deployment dalam proses penyusunan paket ini.
5. Backup database tetap disimpan terpisah. Jangan menghapus folder project lama.
6. `supabase-config.js` memakai konfigurasi anon client yang sebelumnya berhasil login. Jangan pernah mengganti dengan `service_role` key atau mengirim key ke publik.

## Membuka project
1. Extract ZIP.
2. Buka folder `MauRent-Project-Transfer` di VS Code (`File > Open Folder`).
3. Jalankan dengan Live Server dari `index.html`.
4. Untuk mode demo lokal, tambahkan `?demo=1` pada URL Live Server.

## Batas verifikasi
Paket telah diperiksa untuk kelengkapan file yang tersedia dan referensi aset pada `index.html`. Ini bukan pengujian end-to-end terhadap Supabase production. Verifikasi schema/RPC/RLS dan deployment harus dilakukan terpisah setelah backup dan review migration.
