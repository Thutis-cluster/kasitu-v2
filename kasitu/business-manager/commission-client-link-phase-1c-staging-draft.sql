-- KASITU Webs Business Manager
-- Commission Phase 1C: Verified partner-lead/client association (STAGING DRAFT ONLY)
-- Development branch: commission-policy-12-3-13-tier
-- IMPORTANT: Do not run against production. Review, stage, test, and approve first.
-- This additive migration does not alter clients, invoices, payments, or commission snapshots.

begin;

create table if not exists public.sales_partner_lead_client_links (
  id uuid primary key default gen_random_uuid(),
  manager_id uuid not null references auth.users(id) on delete restrict,
  sales_partner_lead_id uuid not null references public.sales_partner_leads(id) on delete restrict,
  client_id uuid not null references public.clients(id) on delete restrict,
  linked_by uuid not null references auth.users(id) on delete restrict,
  linked_at timestamptz not null default now(),
  verification_note text,
  corrected_by uuid references auth.users(id) on delete restrict,
  corrected_at timestamptz,
  correction_reason text,
  unique (sales_partner_lead_id)
);

create index if not exists sales_partner_lead_client_links_manager_idx
  on public.sales_partner_lead_client_links(manager_id, linked_at desc);
create index if not exists sales_partner_lead_client_links_client_idx
  on public.sales_partner_lead_client_links(manager_id, client_id);

create table if not exists public.sales_partner_lead_client_link_events (
  id uuid primary key default gen_random_uuid(),
  manager_id uuid not null references auth.users(id) on delete restrict,
  partner_lead_id uuid not null references public.sales_partner_leads(id) on delete restrict,
  link_id uuid references public.sales_partner_lead_client_links(id) on delete restrict,
  event_type text not null check (event_type in ('linked','corrected')),
  previous_client_id uuid references public.clients(id) on delete restrict,
  new_client_id uuid not null references public.clients(id) on delete restrict,
  actor_id uuid not null references auth.users(id) on delete restrict,
  reason text not null,
  created_at timestamptz not null default now()
);

create index if not exists sales_partner_lead_client_link_events_lead_idx
  on public.sales_partner_lead_client_link_events(manager_id, partner_lead_id, created_at);

alter table public.sales_partner_lead_client_links enable row level security;
alter table public.sales_partner_lead_client_link_events enable row level security;

drop policy if exists sales_partner_lead_client_links_read_owner on public.sales_partner_lead_client_links;
create policy sales_partner_lead_client_links_read_owner
  on public.sales_partner_lead_client_links
  for select to authenticated
  using (manager_id = public.current_business_owner_id()
    and public.current_business_role() = 'owner');

drop policy if exists sales_partner_lead_client_link_events_read_owner on public.sales_partner_lead_client_link_events;
create policy sales_partner_lead_client_link_events_read_owner
  on public.sales_partner_lead_client_link_events
  for select to authenticated
  using (manager_id = public.current_business_owner_id()
    and public.current_business_role() = 'owner');

-- Writes are RPC-only; deny direct authenticated writes.
revoke all on public.sales_partner_lead_client_links from public, anon, authenticated;
revoke all on public.sales_partner_lead_client_link_events from public, anon, authenticated;
grant select on public.sales_partner_lead_client_links to authenticated;
grant select on public.sales_partner_lead_client_link_events to authenticated;

create or replace function public.link_sales_partner_lead_client(
  p_partner_lead_id uuid,
  p_client_id uuid,
  p_verification_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_owner uuid;
  v_link_id uuid;
  v_lead public.sales_partner_leads%rowtype;
  v_client public.clients%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Sign in is required.';
  end if;

  v_owner := public.current_business_owner_id();
  if v_owner is null or public.current_business_role() <> 'owner' then
    raise exception 'Only the Business Manager owner can link partner leads to clients.';
  end if;

  select * into v_lead
  from public.sales_partner_leads
  where id = p_partner_lead_id
    and manager_id = v_owner
  for update;

  if not found then
    raise exception 'Partner lead not found for this business.';
  end if;

  if v_lead.status is distinct from 'Won' then
    raise exception 'Only Won partner leads can be linked to clients.';
  end if;

  select * into v_client
  from public.clients
  where id = p_client_id
    and owner_id = v_owner
  for update;

  if not found then
    raise exception 'Client not found for this business.';
  end if;

  if exists (
    select 1 from public.sales_partner_lead_client_links
    where sales_partner_lead_id = p_partner_lead_id
  ) then
    raise exception 'This partner lead is already linked. Use the audited correction process if the link is wrong.';
  end if;

  insert into public.sales_partner_lead_client_links
    (manager_id, sales_partner_lead_id, client_id, linked_by, verification_note)
  values
    (v_owner, p_partner_lead_id, p_client_id, auth.uid(),
     nullif(trim(coalesce(p_verification_note,'')), ''))
  returning id into v_link_id;

  insert into public.sales_partner_lead_client_link_events
    (manager_id, partner_lead_id, link_id, event_type, previous_client_id,
     new_client_id, actor_id, reason)
  values
    (v_owner, p_partner_lead_id, v_link_id, 'linked', null, p_client_id,
     auth.uid(), coalesce(nullif(trim(coalesce(p_verification_note,'')), ''),
       'Owner confirmed partner lead/client relationship.'));

  return v_link_id;
end;
$$;

create or replace function public.correct_sales_partner_lead_client_link(
  p_partner_lead_id uuid,
  p_new_client_id uuid,
  p_reason text
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_owner uuid;
  v_link public.sales_partner_lead_client_links%rowtype;
  v_client public.clients%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Sign in is required.';
  end if;

  v_owner := public.current_business_owner_id();
  if v_owner is null or public.current_business_role() <> 'owner' then
    raise exception 'Only the Business Manager owner can correct partner/client links.';
  end if;

  if nullif(trim(coalesce(p_reason,'')), '') is null then
    raise exception 'A correction reason is required.';
  end if;

  select * into v_link
  from public.sales_partner_lead_client_links
  where sales_partner_lead_id = p_partner_lead_id
    and manager_id = v_owner
  for update;

  if not found then
    raise exception 'Existing verified link not found.';
  end if;

  select * into v_client
  from public.clients
  where id = p_new_client_id
    and owner_id = v_owner
  for update;

  if not found then
    raise exception 'Replacement client not found for this business.';
  end if;

  if v_link.client_id = p_new_client_id then
    raise exception 'The selected client is already linked.';
  end if;

  -- Financial attribution/collection tables are not implemented in this phase.
  -- When those tables are introduced, this correction must be guarded against
  -- existing invoice attributions and collection entries, and require a
  -- reconciliation workflow instead of changing this relation directly.

  insert into public.sales_partner_lead_client_link_events
    (manager_id, partner_lead_id, link_id, event_type, previous_client_id,
     new_client_id, actor_id, reason)
  values
    (v_owner, p_partner_lead_id, v_link.id, 'corrected', v_link.client_id,
     p_new_client_id, auth.uid(), trim(p_reason));

  update public.sales_partner_lead_client_links
  set client_id = p_new_client_id,
      corrected_by = auth.uid(),
      corrected_at = now(),
      correction_reason = trim(p_reason)
  where id = v_link.id
    and manager_id = v_owner;

  return true;
end;
$$;

revoke all on function public.link_sales_partner_lead_client(uuid,uuid,text) from public, anon;
revoke all on function public.correct_sales_partner_lead_client_link(uuid,uuid,text) from public, anon;
grant execute on function public.link_sales_partner_lead_client(uuid,uuid,text) to authenticated;
grant execute on function public.correct_sales_partner_lead_client_link(uuid,uuid,text) to authenticated;

commit;

-- Review checklist before staging execution:
-- * Confirm current_business_owner_id/current_business_role exist and have reviewed grants.
-- * Confirm business_members membership and sales_partner_leads manager_id ownership match.
-- * Test owner, manager, staff, viewer, salesperson, unauthenticated, and cross-business cases.
-- * Test correction history; direct INSERT/UPDATE/DELETE must be denied to authenticated.
-- * Ensure no production SQL has been run.
