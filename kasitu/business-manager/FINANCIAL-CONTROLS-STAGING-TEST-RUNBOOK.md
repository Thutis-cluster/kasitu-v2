# Financial Controls — Staging Test Runbook

## Safety boundary

- Use a disposable local Supabase project or a dedicated staging project only.
- Do not run either SQL file against production.
- Do not reset the database or delete existing records.
- Use two synthetic businesses, two synthetic salespeople in Business A, and Owner/Manager/Staff/Viewer users.
- Never use real client or payment information in these tests.

## 1. Apply and assert the schema

1. Confirm the database is the intended local/staging project and record its project reference.
2. Confirm a recoverable backup exists.
3. Apply `financial-controls-phase-1.sql` once.
4. Run `financial-controls-phase-1-assertions.sql`.
5. Stop if any assertion fails. Save the complete SQL output.

## 2. Required role-isolation tests

| Actor | Action | Expected result |
|---|---|---|
| Salesperson A | Read own leads | Own leads only |
| Salesperson A | Read ledger rows | Own ledger rows only |
| Salesperson A | Read Salesperson B ledger | No rows |
| Salesperson A | Insert/update/delete ledger row | Denied |
| Manager | Verify or reject a payment | Denied |
| Manager | Approve commission or record payout | Denied |
| Staff | Read invoices/payments; attempt writes | Business read access follows membership; invoice/payment writes are denied to Staff by the database role rules |
| Viewer | Read authorised business financial records | Read-only |
| Owner A | Read Business B financial rows | No rows |
| Owner | Configure terms, verify payments, allocate collections, approve and record payouts | Allowed with valid inputs |

For the salesperson test, create two synthetic active sales partners assigned to the same business, with one Won lead each. Create a ledger row for each salesperson through the Owner-only workflow. Authenticate as Salesperson A and verify that the query filtered by their user ID returns only A's rows; then query without a client-side salesperson filter and verify RLS still returns only A's rows.

## 3. Commission calculation cases

Use synthetic values and verify exact cents in the ledger.

1. Base tier: first qualifying sale in the month uses 12.3%.
2. Sales 2–4: each uses 12.3%.
3. Fifth qualifying sale: uses 13%.
4. Sixth sale: uses 13%.
5. Split one sale across multiple verified instalments: the sale retains the rate fixed on its first eligible collection.
6. Exceptional rate: 14% is rejected without Owner approval and a written reason; a properly approved exception records 14%.
7. Client discount: commission basis remains original agreed eligible service value; collection cap uses discounted eligible service payable amount.
8. VAT and separately itemised pass-through amounts: excluded from commission basis and from eligible collection allocation.
9. Historical payment: cannot be verified for cutover commission or allocated.
10. Won lead with no verified eligible collection: no accrual.

## 4. Payment and release cases

- Pending payment cannot be allocated.
- Manager cannot verify a payment.
- Owner verification records an immutable verification event and updates invoice paid/balance totals once.
- Duplicate verification is rejected.
- Rejected payment cannot be allocated.
- Payment created before cutover cannot be verified for commission.
- Allocation cannot exceed remaining eligible sale amount or verified payment amount.
- Per-verified-instalment preference releases the matching proportional commission.
- After-all-invoices-paid preference holds commission until the Owner finalises the invoice set and every linked non-cancelled invoice is fully paid.
- A new invoice added after finalisation must be blocked or require a controlled reopening procedure; verify this before approving the workflow.
- Direct edits to invoice amount_paid/balance_due and direct updates/deletes to financial history must fail.

## 5. Approval, payout, correction cases

- Approval cannot exceed released commission not already approved.
- Payout cannot exceed approved unpaid commission.
- Manager cannot approve or pay commission.
- Missing payout method/reference is rejected.
- Adjustment/reversal requires Owner and written reason.
- Verify that reversal cannot reduce already approved or paid amounts.
- Verify how a verified payment with existing commission allocations is corrected. The current payment-reversal RPC intentionally blocks payments that have any commission allocations; do not bypass this guard. This remains a workflow limitation until a fully linked allocation-level reversal is implemented and tested.

## 6. Cutover and preservation checks

- Existing leads, clients, team memberships, client links and correction history remain present.
- Existing payment records remain present and are not treated as new collections.
- Existing invoice amount_paid is treated as opening balance.
- A legacy Won lead may be configured after cutover but earns nothing until a new eligible payment is verified and allocated.
- Repeated activation returns the original cutover timestamp; it must not reset the cutover.
- Record before/after row counts and the cutover timestamp in the test evidence.

## 7. Evidence required before production review

- SQL assertion output with zero failures.
- Role-isolation screenshots or query outputs for Owner, Manager, Staff, Viewer, Salesperson A and Salesperson B.
- Commission calculation worksheet with exact expected and actual amounts.
- Payment verification and invoice-balance evidence.
- Release/approval/payout ledger sequence.
- Reversal/adjustment evidence.
- Backup verification and preservation row counts.
- Explicit sign-off on unresolved limitations.

Passing the schema assertions alone is not a production sign-off. Complete all role and financial workflow cases in staging first.
