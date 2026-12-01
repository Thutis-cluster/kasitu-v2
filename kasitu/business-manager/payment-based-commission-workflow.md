# Client payment allocation for sales partner commission

## Proposed workflow
1. Mark the sales-partner opportunity Won and confirm the service revenue.
2. Invoice the client in the Business Manager.
3. Record client payment in the existing Payments module.
4. Allocate the collected eligible service amount to the corresponding partner lead.
5. Commission accrues on allocated collected service revenue, proportionally for instalments.
6. Once the monthly performance target is reached, tier calculation is based on qualifying collected sales for the month.

## Allocation rules
- Link allocation to an existing payment record and partner lead.
- Allocation amount is the eligible service-revenue component received; exclude VAT and separately itemized pass-through costs.
- Sum of allocations against a payment may not exceed payment amount.
- Only the Business Manager owner may create/edit/delete allocations.
- Collection entries are audit data; existing payments/invoices are not modified or deleted by the allocation table.
- Commission accrual/payment calculations and UI are a separate implementation step and require staging validation before production.

## Migration
Run sales-partner-payment-allocation-schema.sql only in a staging Supabase project first, after reviewing SQL and checking existing payments, profiles, and sales_partner_leads schema/policies. Do not run on production yet.
