# MauRent — Production Readiness Audit

**Audit date:** 2026-12-16  
**Scope:** Static project/database audit of `index.html`, `app.js`, `supabase-config.js`, `schema.sql`, migrations, audit SQL, and documentation.  
**Status:** Audit complete. No application data or database records have been changed.

## Executive summary

The project is a static single-page application backed by Supabase, with a separate browser-only demo mode. The existing database hardening, accounting, payment, refund, audit, and delete migrations are already represented in the repository. The live Supabase project and live RLS behavior could not be verified from source code alone; database introspection and backup/export must be run in the Supabase SQL Editor.

The repository is clean on the `main` branch and the remote is configured. No reset, migration, credential change, or public deployment change has been made.

## Project structure

- `index.html`: application shell, authentication UI, navigation, modal, branding, CDN dependencies, and page containers.
- `app.js`: state, Supabase data access, demo mode, role checks, dashboard, rental, maintenance, revenue, accounting reports, and operational actions.
- `supabase-config.js`: Supabase URL/key access and `localStorage` configuration overrides.
- `schema.sql`: initial database schema.
- `supabase/migrations/`: hardening and accounting migrations through 2026-11-16.
- `supabase/audits/`: read-only live-database audit SQL.
- `style.css`, `light-theme.css`: application styling.
- `README.md`: setup and migration guidance.
- `FEATURE_PRESERVATION_MATRIX.md`: prior feature and compatibility audit.

## Supabase configuration

- The frontend initializes the public Supabase JavaScript client with URL and anonymous key data.
- The URL and key may be overridden in browser `localStorage`.
- The anonymous key is intended for browser use; it must not be replaced by a `service_role` key.
- Live credentials were not available to this audit as usable session credentials, and live RLS/tenant behavior was not executed.
- Supabase Auth session registration and change listeners are present. Supabase client defaults normally persist the browser session and refresh tokens, but production behavior should be explicitly tested and, preferably, configured with `persistSession: true` and `autoRefreshToken: true`.
- The demo route (`?demo=1`) is isolated from the Supabase client and stores data in browser `localStorage`.

## Database and accounting structures identified

The repository includes operational and accounting tables for:

- `users_profile`
- `inventory_items`
- `rental_orders`
- `rental_order_items`
- `equipment_maintenances`
- `revenue_records`
- `rental_payments`
- `rental_order_refunds`
- `rental_order_audit_log`
- `maintenance_audit_log`
- `accounting_accounts`
- `accounting_periods`
- `accounting_journal_entries`
- `accounting_journal_lines`

Related migrations add views/RPCs for operational and financial reads, role-aware RLS, stock synchronization, accounting posting, one-payment-per-record support, cancel/refund paths, and protected hard-delete workflows.

## Dummy/simulation data found

### Direct demo fallback in source code

`app.js` and `supabase-config.js` contain browser demo seed data, including:

- Five fictitious inventory items.
- A fictional `PT Event Nusantara` rental order.
- Fictional rental order lines.
- A fictional maintenance ticket.
- A fictional DP/revenue record.
- Demo accounts and demo journal entries.

The demo mode is clearly labeled, but it is not a production fallback for an empty Supabase database. Supabase mode and demo mode are selected from configuration and the `demo=1` query parameter.

### Local browser storage

Demo transactions persist in `maurent_demo_v2` in `localStorage`. These records do not appear in Supabase but must be excluded from production browser sessions.

### Live database

Live dummy/simulated data has not been classified because database contents were not available to this static audit. The repository's read-only audit SQL provides the required Supabase-side inventory before reset.

## Current UI empty-state behavior

Static inspection found several explicit empty states, including no upcoming rental, no notification, no inventory, no payment, no refund, and no posted-journal report. The dashboard does not appear to use demo data automatically in normal Supabase mode. Live behavior still requires database testing after reset.

## Preservation list

Preserve without deleting:

- Database schema, tables, columns, views, functions, triggers, and RLS policies.
- Supabase Auth users and login credentials.
- `users_profile`, roles, and role permissions.
- Chart of Accounts and accounting periods.
- System configuration and application code.
- Category and master configuration where it is not itself demonstration data.
- The existing application modules and UI.

The existing inventory master must be classified record-by-record if there is doubt: the reset requirement is to remove simulation stock while retaining valid master/category configuration.

## Preliminary reset scope

Before reset, run the existing read-only audit files in Supabase:

- `supabase/audits/20261104_operational_reset_audit.sql`
- `supabase/audits/20261104_operational_reset_payment_rows.sql`

Preliminary data-cleanup candidates are:

- `rental_order_items`
- `rental_orders`
- `rental_payments`
- `rental_order_refunds`
- `rental_order_audit_log` only if the owner confirms it contains test/delete history to remove
- `revenue_records`
- `equipment_maintenances`
- `maintenance_audit_log` only if it contains test history to remove
- `accounting_journal_lines`
- `accounting_journal_entries`
- relevant inventory simulated stock rows

Do not delete `users_profile`, Auth users, `accounting_accounts`, `accounting_periods`, or category/configuration master records without record-level owner confirmation.

## Audit findings requiring validation before changes

1. Live migration status and schema cache are unknown.
2. Live RLS policies and role assignments are unknown; the SQL Editor audit is required to verify each table policy and every current role.
3. The login account and password must not be read, copied, or committed to source code.
4. Shared-account concurrent sessions may work while Supabase Auth persistence and refresh settings allow it, but this is not proven by source inspection.
5. Historical accounting transactions must not be assumed to be dummy: opening balances and manual adjustments require owner classification.
6. Inventory counters may differ from active rental/maintenance allocations and need reconciliation.
7. Hard-delete protections should remain in place; reset should use a reviewed SQL transaction rather than ad-hoc UI deletion.
8. Demo source code and demo localStorage are not live Supabase data, but production deploys should remove or clearly separate demo entry after go-live.

## Backup and approval gate

Before any permanent reset:

1. Create a clean Git backup/tag or branch.
2. Export the live database schema and data.
3. Export/download the relevant Supabase backups.
4. Run and save every result from the reset audit SQL.
5. Prepare a table-by-table delete list and dependency review.
6. Present the exact reset plan and get explicit written approval.

**No permanent database deletion or public deployment change is requested or executed in this audit phase.**
