# Phase 1C — Staging test runbook (NOT EXECUTED)

This runbook is for a disposable Supabase staging project only. The migration file `commission-client-link-phase-1c-staging-draft.sql` has not been executed, and the tests below have not been run.

## Before staging
- Create/use a separate disposable Supabase project; never use the production project.
- Import the current Business Manager schema in its correct dependency order and create test-only users: owner, manager, staff, viewer, salesperson, and unrelated owner.
- Seed test partner leads and clients for each business with clearly marked TEST data.
- Confirm the test project has the expected helper functions: `current_business_owner_id()`, `current_business_role()`.
- Back up staging and capture schema/grants/RLS before the migration.
- Review the draft SQL and the staging project ID before execution.

## Apply only in staging
Run the draft migration file in the staging SQL editor. Confirm both tables exist and RLS is enabled. Verify grants: authenticated should have SELECT only on link and event tables, and no direct INSERT/UPDATE/DELETE. Confirm RPC EXECUTE grants are authenticated and not anon/public.

## Functional test matrix
| Test | Expected |
|---|---|
| Owner links partner lead to same-business client | RPC succeeds; one link and one 'linked' event created |
| Owner links lead belonging to different business | RPC rejects |
| Owner selects client belonging to different business | RPC rejects |
| Lead already linked, attempts ordinary link again | RPC rejects; existing link unchanged |
| Owner corrects link with blank reason | RPC rejects |
| Owner corrects link with valid reason | Link changes; 'corrected' event records old/new IDs, actor, reason |
| Manager calls linking RPC | Reject |
| Staff/viewer calls linking RPC | Reject |
| Salesperson calls linking RPC | Reject |
| Unauthenticated caller | Reject |
| Authenticated direct INSERT/UPDATE/DELETE on link table | Permission denied |
| Authenticated direct INSERT/UPDATE/DELETE on event table | Permission denied |
| Owner reads own association and history | Allowed |
| Owner attempts read association from another business | No rows returned |
| No link created by fuzzy name match | Confirm only manually selected IDs are linked |
| Existing finance records | Confirm unchanged |

## SQL/API test considerations
- Test RPC through the Supabase authenticated client using each test user's session, not only SQL Editor (SQL Editor often runs with privileged context).
- Record exact expected/actual outcomes and error messages.
- Test duplicate attempts and concurrent link attempts; unique constraint should prevent duplicates.
- Verify owner role from `business_members`, not only legacy `profiles.role`.
- Inspect function definitions and privilege grants after migration.
- Check the event table cannot be modified or deleted directly by authenticated users.
- Verify RLS behavior for SELECT by each role.

## Correction limitation
The correction function is only intended for the pre-attribution stage. Before invoice attribution or collection ledger tables are introduced, update the function to block corrections when any financial attribution or collection exists, and require a separate reconciliation workflow. This test runbook cannot verify that future gate because those tables are not yet implemented.

## Rollback
The current draft is additive. For rollback in staging, preserve any test links/events and take a snapshot first. If rollback is needed, do not drop tables containing test or audit history automatically. Review dependencies and permissions, export the test records, then perform a separately reviewed rollback script in staging. No production rollback script is authorized or included.
