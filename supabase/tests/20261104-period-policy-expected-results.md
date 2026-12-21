# Expected results: period-policy staging fixtures

These are test expectations, not test results. The SQL fixtures use August 2026
economic dates and the current database timestamp for `created_at`; a staging
period covering August 2026 must be open and unpublished during fixture seeding.
After fixtures are created, close or publish the period only for the corresponding
closed-period scenarios.

## Fixture ledger

| Fixture | Source date | Amount | Expected accounting effect |
|---|---:|---:|---|
| DP / advance receipt | 2026-08-29 | Rp140.000 | Dr Kas/Bank 1101 Rp140.000; Cr Uang Muka 2101 Rp140.000. The receipt is marked as a staging-only Owner estimate with a reason. |
| Rental completion | 2026-08-30 (`end_date`) | Rp280.000 total rental | One completion journal: Dr Uang Muka 2101 Rp140.000; Dr Piutang 1201 Rp140.000; Cr Pendapatan Sewa 4101 Rp280.000. The remaining earned-revenue record is Rp140.000; together with the converted DP record, recognized rental revenue totals Rp280.000 exactly once. |
| Settlement | 2026-08-30 | Rp140.000 | Dr Kas/Bank 1101 Rp140.000; Cr Piutang 1201 Rp140.000. Marked as a staging-only Owner estimate. Main rental order becomes fully paid; no second revenue is recognized. |
| Refund | 2026-08-30 | Rp40.000 | Dr Uang Muka 2101 Rp40.000; Cr Kas/Bank 1101 Rp40.000. The test refund order's remaining customer advance is Rp100.000. |
| Maintenance completion | 2026-08-30 | Rp50.000 | Dr Beban Maintenance 5101 Rp50.000; Cr Utang Maintenance 2201 Rp50.000. The date is a staging-only Owner estimate. |
| Legacy income before migration 2600 | Journal originally dated 2026-09-30; service end 2026-08-30 | Rp280.000 | Migration 2600 preserves the original September journal after August is closed, updates the revenue record's recognition/transaction date to August 30, and creates one pending audited correction queue item. |

Expected main-order balances after the fixture seed:

- Cash received: Rp280.000, split between the August 29 advance and August 30
  settlement.
- Rental revenue recognized: Rp280.000, once, at the August 30 service end.
- Receivable: Rp0 after settlement.
- Customer advance liability: Rp0 after completion recognizes the deposit.
- Payment records: one settlement row; the DP remains its existing revenue-source
  row, not a second payment row.
- Completion source journals: exactly one. Date-only correction creates no new
  journal or journal lines.

Five accounting fixtures produce six expected source journals: one DP receipt, one rental
completion, one settlement, one refund-order advance, one refund, and one
maintenance completion. The booked closed-recognition fixture has no journal
until completed after August is closed. The legacy-income fixture adds one
seventh journal dated September 30. Every existing journal must balance. The
main order has three entries and Rp280.000 total cash receipts; the refund
order has Rp140.000 advance received and Rp40.000 refunded.

After completing the reserved order while August is closed, there must be one
pending recognition queue row and no completion journal dated in August. Once
Finance posts the completion adjustment, the fixture adds exactly one
`rental_completion_adjustment` journal in today's open period and one
Rp280.000 earned-revenue record recognized at the original August `end_date`.
No payment is created and there is no duplicate completion journal or revenue.

For the legacy-income fixture, after 2600 runs:

- The original `rental_completion` journal remains dated September 30.
- Exactly one `rental_income` audit and one pending-approval queue entry refer
  to the original journal.
- The source revenue is dated/recognized August 30 and remains Rp280.000.
- No reversal/replacement journal or duplicate revenue is created.
- Admin approval followed by Finance posting applies the as-adjusted date while
  leaving the September as-issued snapshot and original journal unchanged.

The separate migration-2500 RPC test creates two additional orders in the
current open month. The estimated-deposit RPC must return the same order on
idempotent replay, keep its entered deposit date/reason, and create one advance
source. The estimated-settlement RPC must return the same payment on replay,
keep its entered paid date/reason, and have exactly one payment journal. Both
`created_at` timestamps must be later than the economic dates. These are extra
test rows; they are not included in the six-journal base-fixture count.

Migration 2700 adds no seeded transaction. Its read-only schema test must find
the explicit-date maintenance RPC, the legacy compatibility overload, the
completion accounting trigger, and the date-evidence columns. A separate
staging-only behavior test must complete a newly created maintenance ticket
using an explicit economic date and verify exactly one balanced maintenance
journal. If that date's period is closed, the journal uses an open period and
the source/accounting dates are retained separately in the adjustment mapping;
the maintenance `created_at` remains the input timestamp.

## Scenarios and expected state transitions

1. **Open-period correction:** with August open/unpublished, a date change to a
   valid date in August updates the source and its one existing journal date in
   the same transaction. The amount, account lines, `created_at`, and number of
   payments/revenue rows do not change; one audit row is written.
2. **Closed-period request:** close August through the Admin RPC. A date
   correction targeting another period must leave the source and journal
   unchanged and create one `pending_approval` queue row plus its audit row.
3. **Approval/rejection:** Admin approval records its user, timestamp, approved
   adjustment date, and reason; it does not change the source. Admin rejection
   records its actor/reason and leaves source, journal, and amount unchanged.
4. **Posting:** the approving Admin cannot post. A different Finance user can
   post only if the approved adjustment period is still open/unpublished.
   Posting changes the as-adjusted date mapping and audit/queue state, not the
   journal amount or lines. Replaying a posted correction must not create
   another adjustment, payment, revenue row, journal, or journal line.
5. **Status race:** if the approved adjustment period is closed or published
   before Finance posts, posting fails atomically and leaves no partial change.
6. **As-issued versus as-adjusted:** the issued snapshot and original journal
   date remain unchanged; adjusted reports use the approved date. Trial balance
   and balance sheet remain balanced, income and cash amounts remain unchanged,
   and only the report period attribution changes.
7. **RLS/grants:** anon and non-financial authenticated users cannot mutate dates,
   approve, reject, post, or read protected financial rows. Admin may request,
   approve, or reject; Finance may post only after approval by a different user.

## Migration 2600 request semantics

Do not call `update_rental_transaction_date` with `p_source_type = 'rental_income'`
to request a new income date: recognition is derived from rental `end_date`, not
manually chosen. Instead, test the supported legacy backfill path: migration
2600 creates the audit and queue for an existing completion journal whose
accounting date differs from `end_date`; Admin approves that queue and a
different Finance user applies it. A failure in that approval/post path is a
Migration 2600 test failure and blocks production readiness.

The staging fixture seed deliberately does not publish or close periods. Those
state transitions must be executed in separate authenticated sessions so the
period-status and approval race cases can be tested independently.
