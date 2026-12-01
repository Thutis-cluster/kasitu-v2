# Phase 1 — Collection ledger redesign (development plan)

Status: design only; no SQL migration is approved or applied.

## Why the existing draft must be replaced
The current `sales_partner_commission_collections` draft checks manager ownership and the payment total, but it does not robustly verify the client/transaction relationship or cap allocation by the remaining eligible service price for a specific partner sale. It permits UPDATE and DELETE, which is not appropriate for auditable financial history. Frontend validation is not authoritative, and concurrent requests could over-allocate.

## Required data linkage
Before allocation can be accepted, the system must establish the partner sale's identity and business relationship:
- sales partner lead (sales_partner_leads row)
- owner/manager
- client (clients row)
- invoice (invoices row) with matching owner and client
- payment (payments row) with matching owner and invoice/client
- service price and service line(s) that are eligible for commission

The legacy soft-link in lead notes (portal lead reference) is not sufficient by itself for a financial ledger. We must determine a safe, explicit partner-lead-to-client linkage, and handle legacy records without silently guessing.

## Ledger requirements
- Append-only entries: ordinary authenticated users must not UPDATE or DELETE ledger entries.
- Reversal/correction: create a separate compensating entry referencing the original entry, requiring a reason and actor; retain both records.
- Positive collection allocation and reversal entries have explicit entry type and sign/amount rules.
- Transaction date, recorded timestamp, actor, manager/owner, lead, client, invoice, payment, eligible service amount, reference, and correction link are stored.
- Server-side/database-side checks enforce authorization, same-owner/same-client/same-invoice consistency, lead status Won, valid amounts, and caps.
- Cap by remaining eligible service value for that partner sale AND remaining eligible amount of the payment.
- Serialize allocations or lock relevant rows so concurrent requests cannot bypass caps.
- Exclude VAT and separately itemized pass-through costs. If payment/invoice lines cannot identify eligible service revenue, require manager-entered eligible amount with reason and audit, within verified limits.
- Do not change existing payments, invoices, clients, sales partner leads, or commission records as a side effect of ledger migration.

## API and security
- Prefer narrowly scoped SECURITY DEFINER RPCs with fixed search_path, explicit authorization checks, and minimal EXECUTE grants, rather than direct table insert/update/delete.
- RLS: owner can read own ledger; authenticated salesperson reads only their permitted own summarized/ledger data if the UI needs it. Never expose owner-only financial allocation records by default.
- Revoke direct INSERT/UPDATE/DELETE from authenticated if RPC is the intended write path.
- Do not rely on frontend owner-only checks as security enforcement.

## Commission integration
This ledger is for collected client service revenue only. Accrual calculations will be a separate step:
- eligible collection amount × snapshotted commission rate
- partial payments accrue proportionally
- tier qualification requires four qualifying Won sales in the calendar month (Africa/Johannesburg), each with positive service price and at least one verified eligible collection
- once qualified, 13% applies retroactively to that month's qualifying sales' eligible collected amounts, except special approved 14% snapshots and finalized approved/paid history
- standard is 12.3%; 14% requires explicit authorization

## Migration/legacy handling
- Use staging only; no production changes.
- Existing collection table/data, if any, must be inventoried and backed up before any destructive or replacement operation.
- Legacy partner leads without explicit client linkage must be reviewed; don't infer/auto-link from similar names, amounts, or notes without a verified match.
- Unknown historical Won dates must be flagged and excluded from monthly tier calculations until verified.
- Include migration preview queries, test data, rollback steps, and independent review.

## Phase 1 acceptance tests
1. A payment cannot be allocated to a lead from another owner/manager.
2. A payment cannot be allocated to an unrelated client or invoice.
3. Only Won leads with verified client/invoice links can receive allocations.
4. An allocation cannot exceed remaining eligible service value of the sale.
5. Allocations on a payment cannot exceed the payment's eligible amount.
6. Two concurrent allocations cannot exceed either cap.
7. A partial payment allocates only its eligible service component.
8. VAT and pass-through costs are excluded.
9. A salesperson cannot create, alter, reverse, or delete owner allocation records outside authorized RPCs.
10. Owner correction creates a reversal/adjustment entry, with reason, actor, and link to original; original remains.
11. Ledger migration does not mutate existing invoices, payments, leads, partner records, or commission snapshots.
12. Legacy uncertain links are not automatically attributed.

## Next task
Inspect the manager's client/invoice/payment workflow to determine how portal lead references are transferred and what explicit relational linkage can be created safely. Then write a reviewed staging-only SQL/RPC design and tests. Do not connect the existing UI to it until the database design is validated.
