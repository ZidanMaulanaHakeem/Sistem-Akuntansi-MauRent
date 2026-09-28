# MauRent — SIA Inventory & Rental Revenue
Vanilla HTML5 + CSS + JavaScript + Tailwind CDN + FontAwesome + Supabase JS v2.

## Jalankan
1. Extract folder.
2. Buka di VS Code.
3. Jalankan `index.html` dengan Live Server.
4. Tanpa Supabase, aplikasi otomatis berjalan Demo Mode memakai localStorage.

## Supabase
1. Buat project Supabase.
2. Jalankan seluruh `schema.sql` di SQL Editor.
3. Isi `MAURENT_CONFIG` di `supabase-config.js` dengan Project URL dan anon key, atau gunakan localStorage:
   - `maurent_supabase_url`
   - `maurent_supabase_anon`
4. Aktifkan Email/Password di Supabase Authentication jika ingin login cloud.

## Catatan akuntansi
- DP dicatat sebagai `unearned_revenue`.
- Pendapatan efektif dapat dicatat sebagai `earned_revenue` saat event selesai/diakui.
- Denda dicatat sebagai `overdue_penalty`.
- Maintenance dipisahkan dari stok ready.
