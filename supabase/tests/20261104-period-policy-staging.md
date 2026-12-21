# Validasi PostgreSQL staging: kebijakan periode transaksi

Dokumen ini adalah prosedur validasi, bukan bukti bahwa tes sudah dijalankan.
Jangan gunakan project production. Seluruh migrasi, fixture, dan koreksi di
prosedur ini harus dijalankan hanya pada project staging terpisah.

## 1. Prasyarat dan batas keselamatan

1. Di Supabase Dashboard, pilih **New project** dan buat project baru dengan
   nama yang jelas menyebut `STAGING` (misalnya `maurent-period-policy-staging`).
   Pilih organisasi/region yang sesuai kebijakan internal, buat password
   database staging yang unik, dan simpan di password manager organisasi.
   Jangan menyalin password, project ref, anon key, atau connection string
   production. Tidak diperlukan dan jangan pernah meminta/menaruh service-role
   key di frontend.
2. Setelah project siap, buka Overview dan pastikan project ref/domain yang
   terlihat adalah project staging yang baru dibuat. Jangan lanjut bila project
   ref masih merujuk ke production atau belum dapat diverifikasi. Supabase SQL
   Editor tidak memberi cara SQL yang portable untuk membuktikan project ref
   koneksi; file guard mengharuskan operator memasukkan ref yang baru diverifikasi
   secara manual dan persetujuan eksplisit, serta menolak project ref production
   yang dikonfigurasi untuk website ini. Guard adalah pengaman tambahan, bukan
   pengganti pemeriksaan Dashboard.
3. Gunakan project staging kosong untuk baseline deterministik. Buka
   **SQL Editor → New query**, buka `schema.sql` lokal, tempel seluruh isinya,
   lalu Run. Pastikan berhasil sebelum lanjut. Jangan tempel `schema.sql` pada
   database yang sudah berisi data.
4. Di SQL Editor yang sama, jalankan setiap migration repository satu file per
   query, dalam urutan timestamp, sampai migration 2300. Jalankan seluruh
   dependensi sebelum 2400:
   `20261027080000`, `20261027090000`, `20261103080000`, lalu
   `20261104090000` dan berurutan semua file
   `20261104120000` sampai `20261104230000`. Buka tiap file lokal,
   tempel isinya ke query baru, tekan Run, dan simpan hasil/error. Jangan lanjut
   setelah error; jangan menjalankan SQL ini pada production.
5. Setelah dependensi berhasil, jalankan Migration 2400 lalu 2500, satu file
   per query. Jalankan ulang 2400 dan 2500 sekali lagi pada staging untuk uji
   idempotensi sebelum membuat fixtures. Bandingkan row counts dan pastikan
   tidak ada transaksi/jurnal duplikat. **Jangan jalankan 2600 dulu**; satu
   fixture legacy harus ada agar backfill 2600 dapat diuji dengan realistis.
6. Setelah project ref diverifikasi, jalankan file
   `supabase/tests/20261104-00-staging-guard.sql` setelah mengganti
   `REPLACE_WITH_STAGING_PROJECT_REF` dengan ref staging. File menolak
   placeholder dan project ref production yang dikonfigurasi untuk website ini.
   It also creates a dedicated item `STG-PERIOD-TEST` used only by fixtures;
   never reuse a real asset for these tests. Jangan jalankan guard setup di
   production.
7. Di **Authentication → Users**, buat tiga akun staging terpisah: Admin,
   Finance, dan akun non-finansial. Gunakan alamat email khusus staging dan
   jangan memakai kredensial production. Dari SQL Editor sebagai database
   administrator, lihat UUID akun staging dan tetapkan role aplikasi:

   ```sql
   select id, email from auth.users
   where email in ('staging-admin@example.invalid',
                   'staging-finance@example.invalid',
                   'staging-crew@example.invalid');
   ```

   ```sql
   do $$
   declare
     v_rows integer;
   begin
     if not exists (
       select 1 from public.maurent_staging_test_guard
       where singleton and environment = 'staging'
         and staging_project_ref ~ '^[a-z0-9]{20}$'
         and staging_project_ref <> 'mytahbgrhklhoyygijgg'
         and confirmation =
           'I VISUALLY VERIFIED THIS IS A DEDICATED NON-PRODUCTION STAGING PROJECT'
     ) then
       raise exception 'Staging guard is missing or invalid';
     end if;

     update public.users_profile set role = 'admin'
     where id = 'GANTI_DENGAN_UUID_ADMIN_STAGING';
     get diagnostics v_rows = row_count;
     if v_rows <> 1 then raise exception 'Admin staging profile must match exactly one row'; end if;

     update public.users_profile set role = 'finance'
     where id = 'GANTI_DENGAN_UUID_FINANCE_STAGING';
     get diagnostics v_rows = row_count;
     if v_rows <> 1 then raise exception 'Finance staging profile must match exactly one row'; end if;

     update public.users_profile set role = 'crew_technician'
     where id = 'GANTI_DENGAN_UUID_CREW_STAGING';
     get diagnostics v_rows = row_count;
     if v_rows <> 1 then raise exception 'Crew staging profile must match exactly one row'; end if;
   end $$;
   ```

   Pastikan tepat satu profile ter-update per UUID dan semua akun berada di
   project staging.
8. Pada hari ke-5 atau sesudahnya dalam suatu bulan, jalankan
   `supabase/tests/20261104-03-test-date-evidence-rpcs.sql` satu kali sebagai
   Admin staging. Ganti `REPLACE_WITH_STAGING_ADMIN_UUID`. Script menguji RPC
   DP/pelunasan estimasi, bukti alasan, tanggal input yang terpisah, jurnal
   tunggal, dan replay idempotency. Script membuat dua order staging tambahan
   secara persisten.
9. Pastikan periode Agustus dan September 2026 terbuka/belum diterbitkan sebelum
   seed; migration 9000 menyiapkan periode bulanan pada baseline baru:

   ```sql
   select period_start, period_end, is_open, is_published
   from public.accounting_periods
   where period_start in (date '2026-08-01', date '2026-09-01');
   ```

   Tanggal fixture Agustus dan September 2026 harus sudah berlalu ketika
   seluruh seed dijalankan. Jangan membuka kembali periode yang telah
   diterbitkan. Bila salah satunya tertutup/terbit atau tanggal belum berlalu,
   jangan lanjut dengan tanggal fixture ini; gunakan staging baru dan revisi
   tanggal bersama seluruh fixture serta expected-results.
10. Jalankan `supabase/tests/20261104-01-seed-period-policy-fixtures.sql` satu
    kali. Ini membuat DP, pelunasan, pendapatan, refund, maintenance, dan order
    untuk pengujian pengakuan periode tertutup. Inventory master tidak berubah.
11. Sebelum Migration 2600, jalankan
    `supabase/tests/20261104-01a-seed-legacy-income-before-2600.sql`. Ini
    membuat satu jurnal completion legacy bertanggal 30 September, sementara
    tanggal akhir jasa 30 Agustus. Setelah fixture dibuat, tutup Agustus sebagai
    Admin melalui RPC `set_accounting_period_open` (contoh SQL ada pada bagian
    workflow di bawah), tetapi biarkan September dan bulan penyesuaian terbuka.
12. Sekarang jalankan Migration 2600 satu file pada SQL Editor staging. Setelah
    sukses, jalankan ulang 2600 untuk idempotensi dan pastikan audit/queue
    legacy tidak berlipat ganda. Simpan log kedua eksekusi.
13. Jalankan Migration 2700 setelah 2600 berhasil. Jalankan ulang 2700 sekali
    lagi pada staging untuk idempotensi. Pastikan RPC status maintenance
    menerima tanggal selesai eksplisit, trigger completion tetap terpasang, dan
    `created_at` tiket tidak berubah saat tanggal completion berbeda.
14. Jalankan Migration 2800 setelah 2700 berhasil. Jalankan ulang 2800 sekali
    lagi pada staging untuk menguji idempotensi sebelum skenario approval.
    Pastikan approval Finance tidak di-reset, RPC direct-post lama tidak dapat
    dipanggil, dan fungsi maintenance dua argumen menolak tanggal implisit.
15. Jalankan Migration 2900 setelah 2800 berhasil. Jalankan ulang 2900 sekali
    lagi di staging untuk menguji idempotensi. Fungsi posting jurnal kini
    menolak tanggal tanpa periode atau periode tertutup/terbit; fungsi tidak
    memindahkan tanggal jurnal ke `current_date`.
16. Jalankan test staging secara terpisah:
    `20261104-2400-test.sql`, `20261104-2500-test.sql`, dan
    `20261104-2600-test.sql`, `20261104-2700-test.sql`, dan
    `20261104-2800-test.sql`, serta `20261104-2900-test.sql` sebagai pemilik
    database staging. Test 2900 membuat helper dan trigger uji sementara,
    membungkus seluruh perubahan data dalam transaksi yang diakhiri `ROLLBACK`.
    Jalankan `20261104-02-test-period-policy.sql` dan cocokkan dengan
    `20261104-period-policy-expected-results.md`. Jalankan semuanya sebelum
    mengubah queue/fixture; ulangi test 2800 setelah workflow selesai untuk
    memastikan state posted, aktor berbeda, dan jurnal tidak ganda.
17. Uji RPC/RLS dengan akun staging. Di SQL Editor, tes role dapat dilakukan
    sebagai `authenticated` dengan UUID dari akun staging; contoh satu aksi:

    ```sql
    begin;
    set local role authenticated;
    select set_config('request.jwt.claim.sub',
                      'GANTI_DENGAN_UUID_ADMIN_STAGING', true);
    select set_config('request.jwt.claim.role', 'authenticated', true);
    select public.set_accounting_period_open(
      date '2026-08-01', false, 'Staging test: close August fixture period'
    );
    commit;
    ```

    Ulangi pola ini pada query terpisah untuk setiap aksi dan identitas. Untuk
    negative test yang diharapkan gagal, gunakan transaksi `BEGIN` dan
    `ROLLBACK`; jangan `COMMIT` setelah error. Sesi Finance harus memakai UUID
    berbeda dari Admin yang menyetujui. Tes akses yang dijalankan sebagai
    `postgres` saja tidak membuktikan RLS.
18. Jalankan skenario open/closed, completion adjustment, approval, rejection,
    posting, same-actor, status-race, snapshot, locking, rollback, dan replay.
    Gunakan SQL Editor session berbeda untuk konkurensi. Simpan error/SQLSTATE
    yang diharapkan beserta state akhir.
19. Jalankan uji maintenance pada project staging setelah 2800:
    sebagai Admin/Crew, buat tiket staging baru pada aset `STG-PERIOD-TEST`,
    mulai tiket, lalu selesaikan dengan tanggal transaksi historis yang
    berbeda dari tanggal input. Pastikan `completion_date` dan satu jurnal
    `maintenance_completion` mengikuti tanggal yang dipilih, nilai jurnal
    seimbang, dan `created_at` tetap menjadi waktu input. Untuk tanggal pada
    periode tertutup, pastikan Admin membuat antrean tanpa jurnal, Finance
    menyetujui, dan Finance ketiga yang berbeda mem-posting pada periode terbuka.
    Jangan panggil RPC direct-post atau gunakan tiket/aset production.
20. Setelah workflow berhasil diposting, jalankan ulang Migration 2800 sekali
    lagi pada staging. Pastikan queue Finance `approved`/`posted`, waktu dan
    aktor approval, workflow audit, jurnal, snapshot, dan adjustment tidak
    berubah/bertambah. Ini menguji idempotensi setelah ada data workflow nyata.
21. Setelah semua tes, jalankan kembali query invariant read-only di bagian 5
    (dan sesuaikan tanggal berdasarkan koreksi yang telah committed). Jangan
    menghapus fixture untuk membuat tes terlihat lulus. Project staging
    disposable boleh dibuang lewat Dashboard setelah evidence disimpan dan
    project ref diverifikasi sekali lagi.

## 2. Penerapan migration

Urutan target migration:

1. `supabase/migrations/20261104240000_rental_transaction_period_policy.sql`
2. `supabase/migrations/20261104250000_owner_estimated_transaction_dates.sql`
3. `supabase/migrations/20261104260000_general_rental_transaction_dates.sql`
4. `supabase/migrations/20261104270000_maintenance_transaction_date_input.sql`
5. `supabase/migrations/20261104280000_unified_period_correction_approval.sql`
6. `supabase/migrations/20261104290000_harden_accounting_journal_posting.sql`

Jangan lanjut ke file berikutnya bila file sebelumnya gagal. Ikuti urutan
berfase pada langkah 4–12 di atas: 2400 dan 2500 diterapkan/diulang sebelum
fixture, fixture legacy dibuat sebelum 2600, lalu 2600, 2700, dan 2800
diterapkan/diulang berurutan setelah fixture legacy tersedia, kemudian 2900
diterapkan/diulang setelah seluruh dependensinya sukses.
Migration files sendiri tetap portable deployables dan tidak dapat membuktikan
Supabase project ref dari PostgreSQL SQL Editor. Karena itu tidak ada guard SQL
yang dapat menjamin bahwa migration tersebut secara teknis mustahil dijalankan
di production. Operator wajib mengonfirmasi Dashboard project ref tepat sebelum
setiap migration; bila persyaratan "secara teknis tidak dapat dijalankan di
production" wajib dipenuhi, jangan gunakan SQL Editor untuk apply migration dan
gunakan runner terkontrol yang memverifikasi project ref staging sebelum
mengirim SQL. Test dan fixture scripts di direktori `supabase/tests` menolak
berjalan tanpa guard staging yang valid.
Untuk idempotensi, bandingkan jumlah audit, antrean, payment, revenue, jurnal,
dan baris jurnal sebelum/sesudah pengulangan. Eksekusi ulang tidak boleh
menggandakan sumber, audit, antrean koreksi, atau jurnal. Ulangi migration
hanya di staging.

### Rollback Migration 2900

Migration 2900 hanya mengganti definisi fungsi posting dan hak `EXECUTE`; tidak
mengubah baris data atau struktur tabel. Seluruh migration berada dalam satu
transaksi: jika gagal sebelum `COMMIT`, transaksi harus dibatalkan dan migration
tidak boleh ditandai berhasil. Setelah migration berhasil di-commit, jangan
menjalankan ulang definisi lama dari migration 2400 sebagai downgrade otomatis:
definisi lama dapat memindahkan refund/transaksi tertentu ke `current_date`.
Jika ada masalah pasca-penerapan, hentikan sementara alur yang mem-post jurnal,
simpan error/SQLSTATE, lalu terapkan migration forward yang sudah ditinjau dan
diuji di staging. Jangan menghapus jurnal atau mencoba memperbaiki tanggal
secara manual. Downgrade ke fungsi lama hanya boleh menjadi tindakan darurat
yang disetujui pemilik akuntansi/DBA dengan pemahaman bahwa validasi ketat dan
larangan fallback tanggal akan hilang.

## 3. Pemeriksaan skema dan hak akses

Jalankan pemeriksaan berikut sebagai pemilik database staging dan simpan hasil:

```sql
select to_regprocedure('public.update_rental_transaction_date(text,uuid,date,boolean,text)') as update_date_rpc,
       to_regprocedure('public.approve_rental_transaction_date_adjustment(uuid,date,text)') as approve_rpc,
       to_regprocedure('public.reject_rental_transaction_date_adjustment(uuid,text)') as reject_rpc,
       to_regprocedure('public.post_rental_transaction_date_adjustment(uuid,date,text)') as post_rpc,
       to_regprocedure('public.re_request_rental_transaction_date_adjustment(uuid,text)') as reconfirm_legacy_rpc;

select table_name
from information_schema.tables
where table_schema = 'public'
  and table_name in (
    'rental_transaction_date_audit_log',
    'rental_transaction_date_adjustment_queue',
    'rental_transaction_date_workflow_audit',
    'rental_accounting_date_adjustments',
    'accounting_period_report_snapshots'
  )
order by table_name;

select routine_name, grantee, privilege_type
from information_schema.routine_privileges
where routine_schema = 'public'
  and routine_name in (
    'update_rental_transaction_date',
    'approve_rental_transaction_date_adjustment',
    'reject_rental_transaction_date_adjustment',
    'post_rental_transaction_date_adjustment',
    're_request_rental_transaction_date_adjustment'
  )
order by routine_name, grantee, privilege_type;

select schemaname, tablename, rowsecurity
from pg_tables
where schemaname = 'public'
  and tablename in (
    'rental_transaction_date_audit_log',
    'rental_transaction_date_adjustment_queue',
    'rental_transaction_date_workflow_audit',
    'rental_accounting_date_adjustments',
    'accounting_period_report_snapshots'
  )
order by tablename;
```

Expected: all RPCs and tables exist; RLS is enabled on audit, queue, adjustment,
and snapshot tables; execute grants are restricted to `authenticated` as
intended. Verify that `anon` cannot execute the mutating RPCs and that
authenticated non-financial users cannot read financial audit/snapshot rows.
Run the access tests in a real `authenticated` session with staging JWT claims;
SQL Editor as `postgres` bypasses RLS and is not sufficient evidence.
`post_accounting_entry(date,text,text,uuid,jsonb)` is an internal primitive:
only its owner and trusted `SECURITY DEFINER` callers may execute it directly;
`PUBLIC`, `anon`, `authenticated`, and (when present) `service_role` must not
have `EXECUTE`.

The fixture files provide a staging marker, seed, and read-only baseline
assertions:

- `supabase/tests/20261104-00-staging-guard.sql`
- `supabase/tests/20261104-01-seed-period-policy-fixtures.sql`
- `supabase/tests/20261104-01a-seed-legacy-income-before-2600.sql`
- `supabase/tests/20261104-2400-test.sql`
- `supabase/tests/20261104-2500-test.sql`
- `supabase/tests/20261104-2600-test.sql`
- `supabase/tests/20261104-2700-test.sql`
- `supabase/tests/20261104-2800-test.sql`
- `supabase/tests/20261104-2900-test.sql`
- `supabase/tests/20261104-02-test-period-policy.sql`
- `supabase/tests/20261104-03-test-date-evidence-rpcs.sql`
- `supabase/tests/20261104-period-policy-expected-results.md`

The guard requires a manually verified 20-character staging project ref and a
literal confirmation. SQL Editor cannot independently identify the Supabase
project ref in a portable way, so never rely on the guard instead of checking
the Dashboard project before every migration or fixture run. It also rejects
the project ref configured for the current production website. The seed is
persistent and only accepts a fresh fixture registry; do not run it twice on
the same staging project.

## 4. Behavior matrix

Run each case using disposable fixture IDs. Use the actual staging RPC arguments
and role claims. For SQL Editor role tests, set the JWT claims to the UUID of an
existing staging user in `users_profile`, then `SET LOCAL ROLE authenticated`
inside a transaction. The exact role switching syntax may differ between the
Dashboard SQL Editor and the chosen staging test client.

| Case | Action | Required result |
|---|---|---|
| Current/open period | Admin corrects a deposit, settlement, refund, penalty, or completed maintenance date where both source and target periods are open and unpublished. | Source transaction and its single existing journal date update atomically; audit records old/new date, actor, reason, and estimate status. No payment, revenue, journal, or journal-line duplicate. |
| Open-period rental recognition | Complete a rental whose service end date is in an open, unpublished period. | Exactly one earned-revenue source and completion journal use `end_date`; a deposit remains a liability until recognition; payment recording does not recognize revenue again. |
| Closed or published period | Admin requests a correction whose source or target period is closed/published. | Request is audited and pending approval; source transaction and original journal remain unchanged. No new journal is created. |
| Approval | Finance different from the Admin requester approves a pending correction and chooses a valid open, unpublished adjustment date with a reason. | Queue becomes approved; Finance approver and approval data are recorded; source still remains unchanged until posting. |
| Rejection | Finance rejects a pending correction with a reason. | Queue becomes rejected; source/journal remain unchanged; rejection is audited. |
| Same-actor prohibition | The Finance approver attempts to post; then a third Finance user attempts to post. | First attempt fails. The distinct Finance poster may post only while the selected adjustment period remains eligible. |
| Status race | Approve a correction, then close or publish its adjustment period before Finance posts. | Posting fails atomically; queue stays approved or otherwise remains recoverable; no source mutation, adjustment record, or journal is partially written. |
| Duplicate/replay | Submit the same correction twice, replay approval/posting, and submit another unresolved correction for the same source. | No duplicate unresolved queue item or audit-derived journal; replay is rejected or returns the documented existing result without changing amounts. |
| Historical late input | Use August economic dates with December `created_at` for deposit and settlement; use rental `end_date` for recognition. | Operational period follows rental start/end; cash follows actual receipt date; revenue follows recognition date. December receives no economic amount solely due to input time. |
| Transaction types | Exercise deposit, settlement, refund, rental income, and maintenance completion separately. | Each source maps to its correct original journal and report date; a date-only correction does not change amount/account or create journal lines. |
| As-issued publication | Publish a valid period with Admin after all publication validations pass; save the snapshot `snapshot` JSON and its hash. Request and post a later date correction. | Snapshot payload and original journal rows remain unchanged; republishing is rejected; as-issued output remains reproducible from the snapshot/original journal dates. |
| As-adjusted reports | After Finance posts an approved correction, inspect Dashboard, journal, ledger, trial balance, balance sheet, income statement, and cash-flow report using adjusted basis. | Date-sensitive reports use the approved economic date; balances remain mathematically consistent and no source is counted twice. |
| RLS and grants | Attempt the same reads/writes as anon, crew/non-financial authenticated, Admin, Finance, and service role in staging. | Denied roles cannot mutate dates, approve, reject, post, or read protected financial rows; Admin/Finance receive only their documented permissions. |
| Rollback | In a transaction, call a valid posting operation, verify intermediate rows, then roll back; separately force a deliberate failure after preconditions. | All source, queue, adjustment, audit, and journal changes roll back together. No partial data remains. |
| Locking | In two staging sessions, concurrently correct/post the same source and concurrently change the target period state. | Row/period locking serializes conflicting operations; only one valid post succeeds and no duplicate journal or adjustment is created. |
| Journal validation | Run `20261104-2900-test.sql` as the staging database owner. | Balanced input succeeds; malformed, unbalanced, negative, dual-sided, zero, over-precision, missing/inactive-account, absent/closed/published-period cases fail; no failed call leaves an entry or lines. The script ends in `ROLLBACK`. |
| Concurrent journal replay | Use two SQL Editor sessions and follow the two-session test below. | The second call blocks on the source advisory lock, then returns the first journal ID after session A commits; exactly one journal and its lines exist. |

### Two-session journal posting race test (Migration 2900)

Use a staging-only UUID not used by any other fixture. In session A, start a
transaction and post a balanced entry, but do not commit yet:

```sql
begin;
select public.post_accounting_entry(
  current_date,
  'Staging concurrency test',
  'staging_journal_concurrency',
  'REPLACE_WITH_UNIQUE_STAGING_UUID',
  '[{"account_code":"1101","debit":125.50,"credit":0},
    {"account_code":"4101","debit":0,"credit":125.50}]'::jsonb
);
-- Keep this session open; record the returned journal ID.
```

In session B, call the same RPC with the same date, source type, source UUID,
and balanced lines. The call should wait while A holds the advisory transaction
lock. Commit session A; session B should then return the same journal ID. Commit
session B and verify exactly one row for that `(source_type, source_id)` and
exactly two journal lines. This test leaves one clearly labeled journal in the
disposable staging project; do not run it in production. For the close/post
race, repeat with session A posting while session B invokes
`set_accounting_period_open` as a staging Admin. The operation that obtains the
period row lock first completes first; if closure commits first, the journal
post must fail rather than switch its date.

### SQL Editor workflow example: closed-period Admin request / Finance approval / Finance posting

Migration 2800 supersedes the older Admin-approval/direct-post flow described
in any earlier revision of this runbook. All closed-period correction tests
must use an Admin requester, a Finance approver, and a different Finance poster.

Run each block as a separate SQL Editor query. Replace the UUID placeholders
with staging Auth user IDs only. Commit successful state transitions; run
expected-denial cases separately and roll them back. Do this after baseline
assertions and before publishing September:

1. As staging Admin, close August:

   ```sql
   begin;
   set local role authenticated;
   select set_config('request.jwt.claim.sub', 'STAGING_ADMIN_UUID', true);
   select set_config('request.jwt.claim.role', 'authenticated', true);
   select public.set_accounting_period_open(
     date '2026-08-01', false, 'Staging test: close August'
   );
   commit;
   ```

2. As Admin, complete the isolated closed-recognition order created by the seed.
   The completion trigger should enqueue recognition without an August journal:

   ```sql
   begin;
   set local role authenticated;
   select set_config('request.jwt.claim.sub', 'STAGING_ADMIN_UUID', true);
   select set_config('request.jwt.claim.role', 'authenticated', true);
   update public.rental_orders
   set order_status = 'completed'
   where id = (
     select order_id from public.maurent_period_test_fixtures
     where fixture_key = 'closed_recognition'
   );
   commit;
   ```

   Verify one `pending` row in `rental_recognition_adjustment_queue`, one
   `pending_approval` row in `rental_transaction_date_adjustment_queue`, and no
   completion journal. Migration 2800 automatically creates the unified
   request for a new closed-period completion. Do not call the legacy direct
   posting RPC.

   ```sql
   begin;
   set local role authenticated;
   select set_config('request.jwt.claim.sub', 'STAGING_FINANCE_APPROVER_UUID', true);
   select set_config('request.jwt.claim.role', 'authenticated', true);
   select public.approve_rental_transaction_date_adjustment(
     (select queue.audit_log_id
      from public.rental_transaction_date_adjustment_queue queue
      join public.maurent_period_test_fixtures fixture
        on fixture.fixture_key='closed_recognition'
       and fixture.order_id=queue.source_id
      where queue.source_type='rental_completion'
        and queue.status='pending_approval'),
     current_date,
     'Staging Finance approval for closed-period completion'
   );
   commit;
   ```

   Then post using a second Finance user distinct from both Admin and approver:

   ```sql
   begin;
   set local role authenticated;
   select set_config('request.jwt.claim.sub', 'STAGING_FINANCE_POSTER_UUID', true);
   select set_config('request.jwt.claim.role', 'authenticated', true);
   select public.post_rental_transaction_date_adjustment(
     (select queue.audit_log_id
      from public.rental_transaction_date_adjustment_queue queue
      join public.maurent_period_test_fixtures fixture
        on fixture.fixture_key='closed_recognition'
       and fixture.order_id=queue.source_id
      where queue.source_type='rental_completion'
        and queue.status='approved'),
     current_date,
     'Staging Finance posting for closed-period completion'
   );
   commit;
   ```

   Expected: one `rental_completion_adjustment` journal dated in the open
   period, one recognition queue row marked posted, earned revenue totaling
   Rp280.000 with `recognition_date` equal to the August `end_date`, no payment
   row, and three distinct requester/approver/poster users.
3. As the same Admin, request a deposit-date correction. Since August is closed,
   the source and journal must remain unchanged and a pending queue item is
   created:

   ```sql
   begin;
   set local role authenticated;
   select set_config('request.jwt.claim.sub', 'STAGING_ADMIN_UUID', true);
   select set_config('request.jwt.claim.role', 'authenticated', true);
   select public.update_rental_transaction_date(
     'deposit',
     (select source_id from public.maurent_period_test_fixtures
      where fixture_key = 'deposit'),
     date '2026-08-28', true,
     'Staging test estimate: move receipt date; no external evidence'
   );
   commit;
   ```

4. Inspect and copy the matching audit UUID as the SQL Editor owner, without
   changing data:

   ```sql
   select id, source_type, source_id, old_transaction_date,
          new_transaction_date, old_accounting_date, new_accounting_date
   from public.rental_transaction_date_audit_log
   where source_id = (
     select source_id from public.maurent_period_test_fixtures
     where fixture_key = 'deposit'
   )
   order by created_at desc
   limit 1;
   ```

5. As a staging Finance user different from the Admin requester, approve using today's date in the currently open,
   unpublished period. Substitute the audit UUID from the previous result:

   ```sql
   begin;
   set local role authenticated;
   select set_config('request.jwt.claim.sub', 'STAGING_FINANCE_APPROVER_UUID', true);
   select set_config('request.jwt.claim.role', 'authenticated', true);
   select public.approve_rental_transaction_date_adjustment(
     'STAGING_AUDIT_UUID', current_date,
     'Staging Finance approval for date-only correction'
   );
   commit;
   ```

6. First try posting as the approver in a separate transaction: it must fail
   with the different-actor restriction and must not partially update anything.
   Then post as another staging Finance user:

   ```sql
   begin;
   set local role authenticated;
   select set_config('request.jwt.claim.sub', 'STAGING_FINANCE_POSTER_UUID', true);
   select set_config('request.jwt.claim.role', 'authenticated', true);
   select public.post_rental_transaction_date_adjustment(
     'STAGING_AUDIT_UUID', current_date,
     'Staging Finance applies approved date-only correction'
   );
   commit;
   ```

7. Request a refund-date correction as Admin and reject it while it is still
   pending by calling `reject_rental_transaction_date_adjustment(audit_uuid, reason)`
   as Finance different from the requester. For successful approval/posting, use a separate settlement or
   maintenance fixture. For a status-race test, create another approved request,
   close its adjustment period as Admin in another session, and then attempt
   posting as Finance; it must fail atomically. Use a disposable staging project
   because these committed transitions intentionally alter fixture state.

8. For the migration-2600 legacy-income correction, publish September before
   approving/posting its pre-seeded queue. As Admin, publish September and save
   the snapshot hash:

   ```sql
   begin;
   set local role authenticated;
   select set_config('request.jwt.claim.sub', 'STAGING_ADMIN_UUID', true);
   select set_config('request.jwt.claim.role', 'authenticated', true);
   select public.publish_accounting_period(
     date '2026-09-01', 'Staging as-issued snapshot before legacy correction'
   );
   commit;
   ```

   ```sql
   select encode(digest(snapshot::text, 'sha256'), 'hex') as snapshot_sha256
   from public.accounting_period_report_snapshots
   where period_start = date '2026-09-01';
   ```

9. Find the audit ID by joining the `legacy_income` fixture to its
   `rental_income` audit. Migration-backfilled requests have no verified
   requester (`actor_id` is null); first call
   `re_request_rental_transaction_date_adjustment(audit_uuid, reason)` as Admin
   to record an explicit request event. A Finance user approves it for today's
   open adjustment period; a different Finance user posts it using the same
   workflow/RPCs above. Do not assign or infer a historical requester.

   As Admin, the re-confirmation can be run as follows after verifying the
   matching audit UUID:

   ```sql
   begin;
   set local role authenticated;
   select set_config('request.jwt.claim.sub', 'STAGING_ADMIN_UUID', true);
   select set_config('request.jwt.claim.role', 'authenticated', true);
   select public.re_request_rental_transaction_date_adjustment(
     (select audit.id
      from public.rental_transaction_date_audit_log audit
      join public.maurent_period_test_fixtures fixture
        on fixture.fixture_key='legacy_income'
       and fixture.source_id=audit.source_id
      where audit.source_type='rental_income'
      order by audit.created_at desc
      limit 1),
     'Admin staging explicitly re-confirms the legacy request'
   );
   commit;
   ```
   Verify that the original completion journal still has `entry_date =
   2026-09-30`, the adjusted transaction date is `2026-08-30`, no journal pair
   was added, and the snapshot hash is identical before and after posting.

For approval race coverage, use two independent sessions: session A approves the
correction; session B changes period state; session A then attempts to post.
Repeat with two Finance sessions attempting to post the same approved queue.
Record SQLSTATE and resulting queue/source/journal state for both sessions.

## 5. Ledger and report invariants

Run these checks after each successful scenario and again after migration replay:

```sql
-- Every posted journal must balance.
select entry.id, entry.source_type, entry.source_id, entry.entry_date,
       round(sum(line.debit), 2) as debit,
       round(sum(line.credit), 2) as credit
from public.accounting_journal_entries entry
join public.accounting_journal_lines line on line.journal_entry_id = entry.id
group by entry.id, entry.source_type, entry.source_id, entry.entry_date
having round(sum(line.debit), 2) <> round(sum(line.credit), 2);

-- A date-only correction must not create duplicate source journals.
select source_type, source_id, count(*) as journal_count
from public.accounting_journal_entries
where source_type in (
  'rental_advance_receipt', 'rental_payment', 'rental_advance_refund',
  'rental_completion', 'rental_completion_adjustment',
  'rental_penalty_assessed', 'maintenance_completion'
)
group by source_type, source_id
having count(*) > 1;

-- Idempotency keys must remain unique.
select idempotency_key, count(*)
from public.rental_payments
where idempotency_key is not null
group by idempotency_key
having count(*) > 1;

-- Correction rows must only have recognized queue states.
select status, count(*)
from public.rental_transaction_date_adjustment_queue
group by status
order by status;

-- No approved/posted correction may have the approver also as poster.
select id, status, approved_by, posted_by
from public.rental_transaction_date_adjustment_queue
where status = 'posted' and approved_by = posted_by;
```

The first, second, third, and final queries must return no rows for the test
fixtures. Investigate pre-existing duplicate sources separately; do not make a
test pass by deleting or rewriting them. For every published fixture period,
compare the saved snapshot JSON/hash before and after correction and verify the
snapshot is not updateable by authenticated Admin/Finance. Compare as-adjusted
totals against the same source rows, not just chart appearance. A balanced
journal alone does not prove that the correct date, account, or report basis was
used.

## 6. Completion evidence and production gate

Attach, outside this repository if it contains sensitive staging data:

- Staging project ref (redacted where appropriate), baseline/schema version, and
  migration execution logs.
- Before/after counts for payments, revenue records, journal entries/lines,
  correction audits, queue rows, and report snapshots.
- Role/RLS/GRANT results, SQLSTATEs for expected-denial cases, rollback proof,
  and concurrent-session outcomes.
- As-issued snapshot comparison and as-adjusted results for each required
  financial report.
- `git diff --check`, frontend tests, and a record of any untested case.

Production readiness requires every applicable case to pass on staging, review
of unexpected errors, restore verification, and separate production approval.
No production SQL should be run as part of this test procedure.
