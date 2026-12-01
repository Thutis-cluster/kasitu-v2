# Phase 1C — Verified client link SQL draft (STAGING ONLY)

This file is a **draft migration** for review. It has not been run in any Supabase environment.

## Design notes
- Adds one verified partner-lead/client link per partner lead.
- A client can have multiple partner lead links (distinct opportunities).
- Owner-only SECURITY DEFINER RPCs validate current business owner, role, lead ownership, and client ownership.
- Direct authenticated writes are revoked; link/correction operations run through RPC only.
- Append-only event table records initial link and corrections (old/new client, actor, timestamp, reason).
- Existing business records are not altered.
- Linking is not commission eligibility and does not accrue commission.
- The correction RPC is a development-phase correction only. Once invoice attribution/collection is introduced, correction must be blocked/handled through reconciliation; this draft explicitly flags that dependency.

## Review caveats before staging
1. Current branch schema contains both `current_business_owner_id()` and `current_business_role()`; verify deployment order and exact role semantics in the disposable staging database.
2. Existing sales-partner-lead manager ownership is `manager_id`; ensure it matches the business owner UUID, as the current portal flow expects.
3. The RLS select policy is owner-only. Other roles should not see association data unless an explicitly reviewed access rule is added.
4. The event table is append-only for authenticated users through direct privileges; database owner/service-role access still requires administrative governance.
5. Correction function must be amended in later phases to reject correction after any invoice attribution or collection ledger entries exist.
6. This migration is additive, but table/function names and grants must be checked against staging before execution.

## Manual review matrix
- Owner in own business: link existing same-business client, correction with required reason.
- Manager/staff/viewer: both RPCs denied.
- Salesperson: both RPCs denied; no direct write grants.
- Unauthenticated: denied.
- Owner attempts cross-business client or foreign partner lead: rejected.
- Duplicate link: rejected; no silent overwrite.
- Correction event: retains previous and new client IDs, actor, reason.
- Direct INSERT/UPDATE/DELETE: denied to authenticated.
- Existing clients, leads, invoices, payments, and commission records: unchanged.

**No production execution, deployment, merge, or UI integration is approved by this draft.**
