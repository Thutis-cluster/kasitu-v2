# KASITU Webs Sales Partner Commission Policy (Development Draft)

**Policy status:** Agreed design direction; not deployed.  
**Development branch:** `commission-policy-12-3-13-tier`  
**Production safety:** No production database changes or deployment are authorized by this document.

## Rates
- Standard commission: **12.3%**.
- Monthly performance tier: **13.0%** when a salesperson reaches **4 qualifying sales in one calendar month**.
- Exceptional commission: **14.0% only with documented management approval for a specific sale/campaign**.
- Commission rates are snapshotted on the sale and should not be silently changed after approval or payment.

## Qualification and monthly tier
A sale counts toward the four-sale monthly tier only when:
1. The opportunity is recorded as Won during the relevant calendar month in the Africa/Johannesburg business timezone.
2. The service price is positive and the sale is valid (not cancelled/reversed).
3. At least one eligible client payment has been received and attributed to that sale.

The tier is calculated by month of Won date, not by the date an instalment is collected. The 13% tier applies retroactively to all qualifying sales in that month, but only to eligible collected service revenue. Commission is earned proportionally as eligible payments are collected.

For transparency, the system must show how the salesperson reached the qualifying count and which sales/collections were included.

## Eligible collected revenue
- Accrue commission only on service revenue actually received from the client and correctly linked to the salesperson's qualifying sale.
- Exclude VAT and separately itemised pass-through costs.
- Partial payments accrue proportionally; no commission is accrued on unpaid invoice balances.
- A payment must be attributable to the same client/transaction as the partner sale. Manager-entered allocation must be validated server-side/database-side, not only in the UI.
- Allocation caps must prevent exceeding either the eligible service price remaining for the sale or the eligible payment amount remaining.
- Avoid duplicate allocations and concurrent over-allocation.

## Approval and payout
- Accrued commission is distinct from commission approval and payout.
- Only an authorized owner/manager may approve; salespeople cannot approve their own commission.
- Paid status requires a confirmed outgoing payout and records date, method, reference, actor, and amount.
- Finalized approved/paid snapshots must not be silently recalculated or overwritten.
- Corrections to collection or commission history should use explicit reversal/adjustment entries with audit trail, not deletion or silent edits.

## Historical preservation and migration safety
- Do not rewrite existing approved or paid commission amounts/rates/statuses.
- Existing historical 14% snapshots remain unless a separately approved correction is documented.
- Existing records with ambiguous Won dates must not be silently assigned to a month for tier qualification; flag for manual review or leave outside tier counts until verified.
- Test migrations and policies only in a dedicated staging Supabase project using test data.
- Do not deploy, merge, or apply SQL to production until reviewed, tests pass, backups and rollback steps are documented, and the user explicitly approves deployment.

## Required development test cases
1. 1–3 qualifying sales in a month stay at 12.3%.
2. Four qualifying sales in a month trigger 13% for that month's eligible sales, including retroactive tier treatment for eligible collected revenue.
3. Won sales with no collected payment do not count toward the tier and earn no commission.
4. A sale/payment in another month does not incorrectly count as a sale won in the current month.
5. Instalments accrue proportionally and stop at the eligible service price.
6. VAT and separately itemised pass-through amounts are excluded.
7. A payment cannot be allocated across unrelated partner sales/clients.
8. Concurrent allocation attempts cannot over-allocate payment or sale.
9. Reversal/cancellation removes a sale from qualification only through audited correction; approved/paid records are not rewritten.
10. Special 14% exceptions require explicit authorization and remain protected from standard tier recalculation.
11. Salesperson cannot change rates, allocations, approval, or payout status; owner-only controls are enforced by database policies/functions.
12. Legacy records with uncertain Won dates are flagged and excluded from tier calculations until reviewed.

## Next implementation sequence
1. Redesign the collection ledger with immutable entries and reversals, strong transaction/client attribution, server-side validation, and concurrency-safe caps.
2. Implement qualification and monthly tier calculation based on Won date plus at least one eligible collection.
3. Integrate accrual, approval, and payout ledger with immutable snapshots and audit events.
4. Update manager and salesperson UI to clearly distinguish collected revenue, accrued commission, approved commission, and paid commission.
5. Add staging tests and migration/rollback review before any production change.
