# Phase 1B — Owner-confirmed partner lead → client linking workflow

Status: recommended workflow documented for review. No SQL, UI, or production changes.

## Rule
Do not automatically create or match client records when converting a sales partner lead. The Business Manager owner must explicitly choose and confirm the client record that belongs to the partner lead. If the client does not exist yet, the owner can create it through the existing Clients workflow, then return and link it.

## User flow
1. Owner opens the partner lead in Business Manager.
2. Lead is reviewed and, if appropriate, marked Won with confirmed service price.
3. Owner selects “Link verified client”.
4. A searchable client list is shown, with client code, business name, contact, and service.
5. Owner selects the client and reviews a confirmation: partner salesperson, submitted business/contact, requested service, selected client, and existing client details.
6. Owner confirms; the database-side function validates the same-owner relationship and persists the association.
7. The lead displays the linked client code/name and link state.
8. If wrong, owner requests an audited unlink/relink (no silent delete); once invoice attribution or collection exists, unlink requires a reconciliation/correction workflow and cannot simply be removed.

## Permission and integrity rules
- Only authorized Business Manager owner may create, confirm, correct, or unlink associations.
- Sales partner user cannot link leads to clients.
- Link operation must use an authenticated database RPC, not direct table writes.
- RPC checks the manager/owner identity and role server-side.
- Partner lead and client must belong to the same owner/business.
- Association is unique per partner lead; no automatic fuzzy matching or name-based links.
- Allow one client to be linked to more than one partner lead only after owner verification that these are distinct service/sales opportunities.
- Existing links cannot be overwritten silently; correction action records prior and new client, actor, timestamp, and reason.
- Linking itself does not accrue commission; qualifying Won status and verified eligible collections are separate gates.
- Keep lead-notes Portal lead reference for legacy display until migration/backfill is separately reviewed; do not use note text as the authoritative relation after new link workflow is available.

## Data design
Preferred association table (name to confirm in final migration):
- UUID primary key
- manager/owner UUID
- sales_partner_lead UUID FK, unique
- client UUID FK
- linked_by UUID
- linked_at timestamp
- verification note/reason
- correction/unlink event history (append-only audit table or immutable association event ledger)

Avoid placing the only partner lead relation directly on `clients`: one client can legitimately have multiple distinct partner leads. Avoid relying on notes as source of truth.

## UI scope for first implementation
- Owner-only link/search/confirm UI in existing partner-lead edit view.
- Read-only display of linked client code/name and link state for other authorized roles as appropriate.
- Owner-only audited correction action, with mandatory reason, if no invoice attribution/collection has been finalized; otherwise route through financial reconciliation.
- Add no invoice/payment changes yet.
- Add no commission calculations yet.
- Fixing a link must not change old commissions, invoice totals, payments, or partner payout records.

## Acceptance tests
1. Owner can search and link a verified existing client to a partner lead.
2. Client selection confirmation displays the details before saving.
3. Wrong-owner client is rejected by RPC.
4. Salesperson cannot create/change/unlink the association.
5. Duplicate association attempt rejected or idempotently returns existing link without changing it.
6. Existing association cannot be overwritten by ordinary link operation.
7. Correction requires owner and reason, and records history.
8. Link alone does not accrue commission.
9. Legacy notes marker remains readable but is not considered verified client attribution.
10. No automatic client creation or matching occurs.
11. Client may have multiple partner leads only after owner confirmation.
12. Existing business records and historical commission statuses/rates/amounts remain unchanged.

## Next implementation checkpoint
Before implementation, inspect the deployed schema and current owner-role RPC authorization pattern in the development branch (read-only), then design the exact table, RLS, RPCs, event history, and rollback. Keep migration staged in a new file and test against disposable staging data. No production SQL, merge, or deploy without explicit approval.
