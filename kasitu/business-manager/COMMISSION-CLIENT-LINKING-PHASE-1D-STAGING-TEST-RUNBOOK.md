# Phase 1D — Client Attribution Staging Test Runbook

**Status:** Prepared for isolated manual staging execution. No production SQL executed.
**Branch:** `commission-policy-12-3-13-tier`
**Scope:** Verify owner-only client attribution link/correction RPCs and audit events.
**Do not run this document or any associated SQL against the production KASITU Business Manager.**

## 0. Environment safety gate

Use a separate, disposable Supabase project—not a branch of production unless a verified isolated branch environment is available. Confirm the project URL and project reference in the dashboard before any SQL execution. Do not copy production personal data. Create synthetic users and records only.

Before tests:
- Confirm project is a fresh staging project and has no production data.
- Export/backup staging data if anything is to be retained.
- Use separate test identities and sessions; do not impersonate by editing auth claims manually.
- Record SQL file SHA and reviewed commit.
- Stop if any project/environment identity is uncertain.

## 1. Synthetic fixtures

Create separate business owners A and B, with partner leads and clients owned by each. Create test salesperson accounts assigned to owner A and B. Use clearly synthetic records:
- Owner A: lead A1; client A1 and client A2.
- Owner B: lead B1; client B1.
- Non-owner team member for A (manager/staff/viewer as available).
- Salesperson A1 and salesperson B1.

Record each UUID in the test worksheet. Never use real client contact data.

## 2. Expected test matrix

| ID | Actor | Action | Expected |
|---|---|---|---|
| T01 | Owner A | Link own Won partner lead A1 to own client A1 | Success; one verified link and one linked audit event |
| T02 | Owner A | Link lead A1 to client A2 after already linked | Rejected; no second link; no extra successful-link event |
| T03 | Owner A | Link lead A1 to client B1 (cross-business) | Rejected; no mutation |
| T04 | Owner B | Attempt link lead A1 to client A1 | Rejected; no mutation |
| T05 | Salesperson A1 | Call owner linking RPC | Rejected; no mutation |
| T06 | Manager/staff/viewer A | Call owner linking RPC | Rejected; no mutation |
| T07 | Authenticated user | Direct INSERT/UPDATE/DELETE link table | Denied |
| T08 | Authenticated user | Direct INSERT/UPDATE/DELETE audit-event table | Denied |
| T09 | Owner A | Correct link A1 from client A1 to A2 with reason | Success; original event retained; correction event recorded |
| T10 | Owner A | Correction with blank reason | Rejected |
| T11 | Owner A | Correct link to client B1 | Rejected |
| T12 | Owner A | Link non-existent lead/client IDs | Rejected |
| T13 | Owner A | Repeat identical correction | Rejected with 'The selected client is already linked.'; no duplicate correction event |
| T14 | Unauthenticated | Call linking/correction RPC | Rejected |
| T15 | Owner A | Query audit history for A1 | Full chronological original link and correction events visible to authorized owner |
| T16 | Owner A | Attempt to delete or modify attribution audit history | Denied |
| T17 | Owner A | Verify original linked_by and linked_at unchanged after correction | Original metadata retained; correction metadata separate |
| T18 | Owner A | Attempt to link an own partner lead that is not Won | Rejected; no link or audit event created |

## 3. Test execution notes

For each test record:
- Test ID, date/time (UTC), staging project reference (not credentials), actor identity/role.
- Request/result and exact error text.
- Before/after link rows and audit rows.
- Pass/fail and reviewer notes.

Do not paste service-role keys, access tokens, passwords, or secret environment variables into the worksheet or chat.

## 4. Review stop conditions

Stop and do not proceed to Phase 1E if:
- Cross-owner link succeeds.
- Non-owner or salesperson can link/correct.
- Direct writes to link or event tables succeed for authenticated roles.
- Correction overwrites original linking actor/timestamp or fails to append audit history.
- Audit events can be modified/deleted by normal authenticated users.
- Any production project/data is encountered.

## 5. Scope and limitations

This is a test plan, not a claim that the SQL has been executed or verified. The client-linking SQL remains a draft. Review its implementation against this matrix, execute only in disposable staging, and fix all failures before UI integration. Commission collection, rates, approvals, and payout are out of scope for Phase 1D.
