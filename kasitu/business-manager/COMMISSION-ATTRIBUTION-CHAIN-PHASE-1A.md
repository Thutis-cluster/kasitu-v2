# Phase 1A — Attribution chain from partner lead to client, invoice, payment

Status: design based on review of current manager.js; no implementation or database changes performed.

## Existing application behavior verified
- Sales Partner Portal submission inserts a row into `sales_partner_leads` and also creates a Business Manager `leads` row.
- The Business Manager lead's notes include a text marker: `Portal lead reference: <UUID>`.
- `loadData()` reads `sales_partner_leads`, parses this marker from lead notes, and matches partner-lead records.
- Business Manager lead edit syncs status, service_price, commission_status, and manager_notes back to the partner-lead row.
- Clients are created/edited separately; saveClient() does not establish a partner lead relation. It currently has an audit call referencing `payload` although its local object is `base` (a separate code bug to fix in a safe patch).
- Quotation saves have an explicit `client_id`.
- Invoice saves have an explicit `client_id` and optional `quotation_id`; invoice line items are stored as JSON.
- Payment saves have explicit `invoice_id` and `client_id`; payment row carries the invoice number and amount.
- No partner lead ID is stored in client, quotation, invoice, or payment relational columns by this manager workflow.

## Attribution chain goal
Portal lead -> Business Manager lead -> verified client link -> invoice attribution -> recorded payment -> immutable eligible-collection ledger -> commission accrual.

## Proposed relation design (for review; do not apply)
### 1. Partner lead to client association
Create a relation table such as `sales_partner_lead_client_links`:
- id, manager_id, sales_partner_lead_id (unique), client_id, linked_by, linked_at, reason/verification notes
- lead and client must be owned by the same Business Manager
- lead must be Won (or association can be prepared before Won but cannot accrue)
- salesperson lead remains associated with one client per sale; a client can have multiple distinct sales-partner opportunities/services
- link creation through owner-authorized RPC, no direct unrestricted writes
- no fuzzy matching/autolinking; manager selects and confirms the client

This table provides explicit attribution and preserves flexibility for one client to have multiple separate partner opportunities.

### 2. Partner lead to invoice attribution
Create `sales_partner_lead_invoice_attributions`:
- id, manager_id, partner_lead_id, client_id, invoice_id, eligible_service_value, currency, attribution date, creator, notes, audit timestamps
- unique constraint for partner lead + invoice (avoid duplicate attribution)
- same owner, same linked client, invoice.client_id must match, invoice not cancelled, sale is Won
- eligible_service_value must be <= verified commissionable service line amount, excluding VAT, discounts and pass-through costs
- invoice may have multiple attribution rows for different partner leads, but total attributed eligible service value may not exceed verified commissionable invoice service value
- service line verification: invoice JSON currently has no stable line-item IDs. Avoid using unstable array indexes as long-term keys; either add stable line-item UUIDs in invoice line data or require explicit owner verification and store a line-level attribution snapshot (description, quantity, price, eligible amount) with its provenance.
- avoid duplicate/inconsistent links from an invoice or quote.

### 3. Collection ledger
Collection entries reference invoice attribution and the existing payment row:
- same manager, same invoice, same client; payment.invoice_id must match invoice and payment.client_id must match invoice.client_id
- collection amount represents eligible service revenue actually received, excluding VAT and pass-through
- capped against remaining attributed service value and remaining eligible payment amount
- concurrent-safe validation with locking/serializable strategy
- entries append-only; corrections are reversals with a required reason and link to original entry
- collection accrual rate snapshot should be calculated by commission logic, not manually editable in allocation records

## UX proposal
- On an owner editing a Sales Partner lead, add a clear “Link verified client” action with client search/select and confirmation, not automatic matching.
- After client link, show that partner sale in the client record and optionally offer “Attribute invoice” action.
- Invoice attribution should require owner confirmation of eligible service line(s) and amounts. Payments can only be allocated to invoices already attributed to that partner sale.
- UI shows separate totals for invoice attributed service value, eligible collections, accrued commission, approved commission, and paid commission.

## Legacy and edge cases
- Existing Sales Partner leads with no verified client link remain unlinked; do not infer based on similar business names or notes.
- Client may have multiple sales partner leads for different services: each lead is separately linked and separately attributed; duplicate attribution of same service value is prevented.
- Invoices with combined services require explicit line/value attribution; the entire invoice amount must not automatically become eligible.
- Partial client payments should be attributed proportionally or explicitly to service components, capped by attribution and payment remaining.
- Editing invoices/payments after ledger entries exist should be guarded or create reconciliation/reversal events. Existing finance history must not be silently rewritten.

## Confirmed code gap / separate bug
The `saveClient()` function uses `base` for the client payload but the audit call refers to `payload.business_name` and `payload.contact_name`, which appears undefined. Fix separately with a minimal, tested development patch; do not mix it into financial-schema migration.

## Acceptance tests for attribution chain
1. Partner lead cannot link to client under another manager.
2. Link cannot be created for the wrong partner lead/client by salesperson.
3. One partner lead cannot link to multiple clients (unless explicit future policy supports split client relationships).
4. One client may be linked to multiple partner opportunities only when manager verifies distinct services/sales.
5. Invoice attribution requires the linked client and same owner.
6. Invoice line/value attribution cannot exceed eligible service revenue.
7. Multiple partner leads cannot over-attribute the same eligible invoice value.
8. Payment attribution must reference the exact invoice and matching client.
9. Partial payment collection cannot exceed eligible attribution remaining or payment eligible amount remaining.
10. Reversals preserve original collection rows and require reason/authorized actor.
11. Legacy partner leads stay unlinked unless manually verified.
12. Existing quotations, invoices, payments, clients, leads and commission snapshots remain unchanged by new linkage migrations.

## Next development task
Implement a minimal safe manager-side workflow for manually linking a verified partner lead to an existing client on the development branch only, using a database-side RPC/schema design after review. Before writing code, inspect modal/event dispatch and the current Supabase access/policy pattern. No production deployment, merge, or SQL application.
