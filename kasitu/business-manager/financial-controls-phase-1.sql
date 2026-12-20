-- KASITU Webs Financial Controls — Phase 1
-- Additive, review-first migration. Preserves existing clients, team members,
-- sales-partner leads, lead/client links, invoices, and payment history.
-- DO NOT run on production until the staging test suite and cutover checklist pass.
-- Prerequisites: account-schema.sql, team-schema.sql, team-data-access-schema.sql,
-- supabase-schema.sql, sales-partner-schema.sql, audit-schema.sql.

begin;

create extension if not exists pgcrypto;

-- One row per business. Cutover remains NULL until the Owner explicitly activates
-- the financial system at the production launch.
create table if not exists public.financial_control_settings (
  business_owner_id uuid primary key references auth.users(id) on delete restrict,
  cutover_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

insert into public.financial_control_settings(business_owner_id)
select bm.user_id
from public.business_members bm
where bm.role = 'owner' and bm.status = 'active'
on conflict (business_owner_id) do nothing;

-- Per-Manager module grants. No grant means no write access.
create table if not exists public.business_module_permissions (
  business_owner_id uuid not null references auth.users(id) on delete restrict,
  member_user_id uuid not null references auth.users(id) on delete cascade,
  module text not null check (module in ('clients','leads','quotations','invoices','payments','projects','maintenance','expenses','documents')),
  can_write boolean not null default false,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (business_owner_id, member_user_id, module)
);

alter table public.business_module_permissions enable row level security;
alter table public.financial_control_settings enable row level security;
drop policy if exists financial_control_settings_read on public.financial_control_settings;
create policy financial_control_settings_read on public.financial_control_settings
for select to authenticated using (business_owner_id = public.current_business_owner_id());
drop policy if exists financial_module_permissions_read on public.business_module_permissions;
create policy financial_module_permissions_read on public.business_module_permissions
for select to authenticated
using (business_owner_id = public.current_business_owner_id());
drop policy if exists financial_module_permissions_owner_manage on public.business_module_permissions;
create policy financial_module_permissions_owner_manage on public.business_module_permissions
for all to authenticated
using (business_owner_id = public.current_business_owner_id() and public.current_business_role() = 'owner')
with check (business_owner_id = public.current_business_owner_id() and public.current_business_role() = 'owner');

create or replace function public.current_business_can_write(p_module text)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce((
    select case bm.role
      when 'owner' then true
      when 'manager' then coalesce((
        select p.can_write
        from public.business_module_permissions p
        where p.business_owner_id = bm.business_owner_id
          and p.member_user_id = auth.uid()
          and p.module = p_module
      ), false)
      when 'staff' then p_module in ('clients','leads','quotations')
      else false
    end
    from public.business_members bm
    where bm.user_id = auth.uid() and bm.status = 'active'
    limit 1
  ), false);
$$;

-- Replace the self-insert policy so a user cannot create an Owner membership
-- inside another person's business. Invitation acceptance remains the team path.
do $$
declare p record;
begin
  -- RLS policies are permissive by default. Remove every direct INSERT/ALL
  -- policy so no older permissive policy can bypass this guard.
  for p in
    select policyname from pg_policies
    where schemaname='public' and tablename='business_members'
      and cmd in ('INSERT','ALL')
  loop
    execute format('drop policy %I on public.business_members',p.policyname);
  end loop;
end $$;
create policy "business_members_insert_own"
on public.business_members for insert to authenticated
with check (
  user_id = auth.uid()
  and role = 'owner'
  and status = 'active'
  and (business_owner_id is null or business_owner_id = auth.uid())
);

-- Financial configuration for an existing sales-partner lead. A legacy lead may
-- be configured after launch, but no commission is earned until a new verified
-- collection is allocated after cutover.
create table if not exists public.sales_partner_commission_setup (
  sales_partner_lead_id uuid primary key references public.sales_partner_leads(id) on delete restrict,
  business_owner_id uuid not null references auth.users(id) on delete restrict,
  original_service_price numeric(12,2) not null check (original_service_price > 0),
  client_discount numeric(12,2) not null default 0 check (client_discount >= 0),
  vat_excluded numeric(12,2) not null default 0 check (vat_excluded >= 0),
  pass_through_excluded numeric(12,2) not null default 0 check (pass_through_excluded >= 0),
  payable_eligible_service_amount numeric(12,2) generated always as
    (round(original_service_price - client_discount - vat_excluded - pass_through_excluded, 2)) stored,
  release_preference text not null check (release_preference in ('per_verified_instalment','after_all_invoices_paid')),
  approved_rate numeric(5,2) check (approved_rate in (12.30,13.00,14.00)),
  exceptional_rate_reason text,
  configured_by uuid not null references auth.users(id) on delete restrict,
  configured_at timestamptz not null default now(),
  first_eligible_collection_at timestamptz,
  constraint commission_discount_not_over_price check (client_discount < original_service_price),
  constraint commission_exclusions_within_price check (vat_excluded + pass_through_excluded < original_service_price - client_discount),
  constraint commission_14_reason check (approved_rate is distinct from 14.00 or nullif(trim(exceptional_rate_reason),'') is not null)
);

-- Stable derived values are added separately so an already-created staging
-- table can be upgraded without dropping or rewriting its existing records.
alter table public.sales_partner_commission_setup
  add column if not exists commission_basis_amount numeric(12,2)
    generated always as (round(original_service_price - vat_excluded - pass_through_excluded, 2)) stored,
  add column if not exists payable_collection_amount numeric(12,2)
    generated always as (round(original_service_price - client_discount - vat_excluded - pass_through_excluded, 2)) stored;

do $$
begin
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'commission_exclusions_within_price'
      and conrelid = 'public.sales_partner_commission_setup'::regclass
  ) then
    alter table public.sales_partner_commission_setup
      add constraint commission_exclusions_within_price
      check (vat_excluded + pass_through_excluded < original_service_price - client_discount);
  end if;
end $$;

create index if not exists sales_partner_commission_setup_owner_idx
on public.sales_partner_commission_setup(business_owner_id);

alter table public.sales_partner_commission_setup enable row level security;
drop policy if exists sales_partner_commission_setup_read on public.sales_partner_commission_setup;
create policy sales_partner_commission_setup_read on public.sales_partner_commission_setup
for select to authenticated using (business_owner_id = public.current_business_owner_id());

-- Link one or more invoices to the existing sale. Existing invoices remain unlinked.
alter table public.invoices
  add column if not exists sales_partner_lead_id uuid
  references public.sales_partner_leads(id) on delete restrict;
create index if not exists invoices_partner_sale_idx
on public.invoices(owner_id, sales_partner_lead_id);

-- Existing payment rows are explicitly excluded from new commission eligibility.
-- New payment rows default to pending verification.
alter table public.payments
  add column if not exists verification_status text not null default 'legacy_excluded'
  check (verification_status in ('legacy_excluded','pending_verification','verified','rejected','reversed')),
  add column if not exists verified_at timestamptz,
  add column if not exists verified_by uuid references auth.users(id) on delete restrict,
  add column if not exists verification_note text;

alter table public.payments alter column verification_status set default 'pending_verification';

create table if not exists public.payment_verification_events (
  id uuid primary key default gen_random_uuid(),
  business_owner_id uuid not null references auth.users(id) on delete restrict,
  payment_id uuid not null references public.payments(id) on delete restrict,
  event_type text not null check (event_type in ('submitted','verified','rejected','reversed')),
  previous_status text,
  new_status text not null,
  reason text,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now()
);
create index if not exists payment_verification_events_payment_idx
on public.payment_verification_events(payment_id, created_at);

create table if not exists public.commission_collection_allocations (
  id uuid primary key default gen_random_uuid(),
  business_owner_id uuid not null references auth.users(id) on delete restrict,
  sales_partner_lead_id uuid not null references public.sales_partner_leads(id) on delete restrict,
  payment_id uuid not null references public.payments(id) on delete restrict,
  invoice_id uuid not null references public.invoices(id) on delete restrict,
  eligible_service_amount numeric(12,2) not null check (eligible_service_amount > 0),
  allocated_at timestamptz not null default now(),
  allocated_by uuid not null references auth.users(id) on delete restrict,
  idempotency_key uuid not null default gen_random_uuid() unique
);
create index if not exists commission_allocations_sale_idx
on public.commission_collection_allocations(sales_partner_lead_id, allocated_at);
create index if not exists commission_allocations_payment_idx
on public.commission_collection_allocations(payment_id);

create table if not exists public.commission_ledger_entries (
  id uuid primary key default gen_random_uuid(),
  business_owner_id uuid not null references auth.users(id) on delete restrict,
  sales_partner_lead_id uuid not null references public.sales_partner_leads(id) on delete restrict,
  salesperson_id uuid not null references auth.users(id) on delete restrict,
  allocation_id uuid references public.commission_collection_allocations(id) on delete restrict,
  entry_type text not null check (entry_type in ('accrual','release','approval','payout','reversal','adjustment')),
  amount numeric(12,2) not null check (amount > 0),
  commission_rate numeric(5,2) check (commission_rate in (12.30,13.00,14.00)),
  currency text not null default 'ZAR' check (currency = 'ZAR'),
  reference text,
  method text,
  reason text,
  metadata jsonb not null default '{}'::jsonb,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now()
);
create index if not exists commission_ledger_sale_idx
on public.commission_ledger_entries(sales_partner_lead_id, created_at);
create index if not exists commission_ledger_owner_idx
on public.commission_ledger_entries(business_owner_id, created_at desc);

alter table public.payment_verification_events enable row level security;
alter table public.commission_collection_allocations enable row level security;
alter table public.commission_ledger_entries enable row level security;

drop policy if exists payment_verification_events_read on public.payment_verification_events;
create policy payment_verification_events_read on public.payment_verification_events
for select to authenticated using (business_owner_id = public.current_business_owner_id());
drop policy if exists commission_allocations_read on public.commission_collection_allocations;
create policy commission_allocations_read on public.commission_collection_allocations
for select to authenticated using (business_owner_id = public.current_business_owner_id());
drop policy if exists commission_ledger_read on public.commission_ledger_entries;
create policy commission_ledger_read on public.commission_ledger_entries
for select to authenticated using (business_owner_id = public.current_business_owner_id());

-- Sales partners may read only their own ledger rows. They are not business_members;
-- the relationship is resolved through the sale's salesperson_id and manager_id.
drop policy if exists commission_ledger_read_salesperson_self on public.commission_ledger_entries;
create policy commission_ledger_read_salesperson_self
on public.commission_ledger_entries
for select to authenticated
using (
  exists (
    select 1
    from public.sales_partner_leads spl
    where spl.id = commission_ledger_entries.sales_partner_lead_id
      and spl.salesperson_id = auth.uid()
      and spl.manager_id = commission_ledger_entries.business_owner_id
  )
);
grant select on public.commission_ledger_entries to authenticated;

-- Apply per-module write grants at the database layer. Replacing every
-- existing policy is necessary because permissive policies combine with OR.
do $$
declare
  v_table text;
  v_module text;
  v_policy record;
begin
  foreach v_table in array array['clients','leads','quotations','projects','maintenance','expenses','documents']
  loop
    if to_regclass('public.'||v_table) is null then
      continue;
    end if;
    v_module := v_table;
    for v_policy in
      select policyname from pg_policies
      where schemaname='public' and tablename=v_table
    loop
      execute format('drop policy %I on public.%I',v_policy.policyname,v_table);
    end loop;
    execute format(
      'create policy %I on public.%I for select to authenticated using (owner_id = public.current_business_owner_id())',
      v_table||'_financial_read',v_table);
    execute format(
      'create policy %I on public.%I for insert to authenticated with check (owner_id = public.current_business_owner_id() and public.current_business_can_write(%L))',
      v_table||'_financial_insert',v_table,v_module);
    execute format(
      'create policy %I on public.%I for update to authenticated using (owner_id = public.current_business_owner_id() and public.current_business_can_write(%L)) with check (owner_id = public.current_business_owner_id() and public.current_business_can_write(%L))',
      v_table||'_financial_update',v_table,v_module,v_module);
    execute format(
      'create policy %I on public.%I for delete to authenticated using (owner_id = public.current_business_owner_id() and public.current_business_role() = %L)',
      v_table||'_financial_delete',v_table,'owner');
  end loop;
end $$;

-- Remove older permissive policies on sensitive financial tables before adding
-- the controlled policies. PostgreSQL permissive policies combine with OR.
do $$
declare p record;
begin
  -- Only invoice/payment policies are replaced here. Keep the read policies
  -- already created above for the setup, verification, allocation and ledger
  -- tables; dropping them would accidentally hide financial history.
  for p in
    select schemaname, tablename, policyname
    from pg_policies
    where schemaname = 'public'
      and tablename in ('invoices','payments')
  loop
    execute format('drop policy %I on %I.%I', p.policyname, p.schemaname, p.tablename);
  end loop;
end $$;

create policy invoices_financial_read on public.invoices
for select to authenticated using (owner_id = public.current_business_owner_id());
create policy invoices_financial_insert on public.invoices
for insert to authenticated with check (
  owner_id = public.current_business_owner_id()
  and public.current_business_can_write('invoices')
);
create policy invoices_financial_update on public.invoices
for update to authenticated using (
  owner_id = public.current_business_owner_id()
  and public.current_business_can_write('invoices')
) with check (
  owner_id = public.current_business_owner_id()
  and public.current_business_can_write('invoices')
);
create policy invoices_financial_delete on public.invoices
for delete to authenticated using (
  owner_id = public.current_business_owner_id()
  and public.current_business_role() = 'owner'
);

create policy payments_financial_read on public.payments
for select to authenticated using (owner_id = public.current_business_owner_id());
create policy payments_financial_insert on public.payments
for insert to authenticated with check (
  owner_id = public.current_business_owner_id()
  and public.current_business_can_write('payments')
  and verification_status = 'pending_verification'
  and verified_at is null and verified_by is null
);
create policy payments_financial_update on public.payments
for update to authenticated using (
  owner_id = public.current_business_owner_id()
  and public.current_business_can_write('payments')
  and verification_status = 'pending_verification'
) with check (
  owner_id = public.current_business_owner_id()
  and public.current_business_can_write('payments')
  and verification_status = 'pending_verification'
  and verified_at is null and verified_by is null
);
-- Payment rows are never deleted. Corrections must use controlled reversal events.

-- Only owners may create/update a sale's commission configuration.
-- No direct INSERT/UPDATE/DELETE policy is granted on commission setup.
-- The Owner-only SECURITY DEFINER configuration RPC is the sole write path.

-- Document storage reads remain available to authorised business members.
-- Upload, replace and delete require the Owner or an explicitly granted Manager.
drop policy if exists "business_documents_insert_own" on storage.objects;
create policy "business_documents_insert_own" on storage.objects
for insert to authenticated
with check (
  bucket_id='business-documents'
  and (storage.foldername(name))[1]=public.current_business_owner_id()::text
  and public.current_business_can_write('documents')
);
drop policy if exists "business_documents_update_own" on storage.objects;
create policy "business_documents_update_own" on storage.objects
for update to authenticated
using (
  bucket_id='business-documents'
  and (storage.foldername(name))[1]=public.current_business_owner_id()::text
  and public.current_business_can_write('documents')
)
with check (
  bucket_id='business-documents'
  and (storage.foldername(name))[1]=public.current_business_owner_id()::text
  and public.current_business_can_write('documents')
);
drop policy if exists "business_documents_delete_own" on storage.objects;
create policy "business_documents_delete_own" on storage.objects
for delete to authenticated
using (
  bucket_id='business-documents'
  and (storage.foldername(name))[1]=public.current_business_owner_id()::text
  and public.current_business_role()='owner'
);

-- Append-only financial history.
create or replace function public.reject_financial_history_mutation()
returns trigger language plpgsql set search_path = public, pg_temp as $$
begin
  raise exception 'Financial history is append-only. Use an audited reversal or adjustment.';
end $$;

drop trigger if exists payment_verification_events_append_only on public.payment_verification_events;
create trigger payment_verification_events_append_only
before update or delete on public.payment_verification_events
for each row execute function public.reject_financial_history_mutation();
drop trigger if exists commission_allocations_append_only on public.commission_collection_allocations;
create trigger commission_allocations_append_only
before update or delete on public.commission_collection_allocations
for each row execute function public.reject_financial_history_mutation();
drop trigger if exists commission_ledger_append_only on public.commission_ledger_entries;
create trigger commission_ledger_append_only
before update or delete on public.commission_ledger_entries
for each row execute function public.reject_financial_history_mutation();

-- Prevent browser edits to invoice paid/balance totals. The payment verification RPC
-- is the only path that can update these fields after cutover.
create or replace function public.guard_invoice_paid_totals()
returns trigger language plpgsql set search_path = public, pg_temp as $$
declare v_financial_rpc boolean := current_setting('kasitu.financial_rpc', true) = 'on';
begin
  if tg_op = 'INSERT' then
    if coalesce(new.amount_paid,0) <> 0 and not v_financial_rpc then
      raise exception 'New invoices start with zero paid. Record and verify a payment instead.';
    end if;
    if coalesce(new.amount_paid,0) > coalesce(new.total,0) then
      raise exception 'Invoice total cannot be less than its opening paid amount.';
    end if;
  else
    if new.amount_paid is distinct from old.amount_paid and not v_financial_rpc then
      raise exception 'Invoice amount paid is system controlled. Verify a payment instead.';
    end if;
    if new.balance_due is distinct from old.balance_due and not v_financial_rpc then
      raise exception 'Invoice balance due is system controlled.';
    end if;
    if new.total is distinct from old.total and new.total < coalesce(old.amount_paid,0) then
      raise exception 'Invoice total cannot be reduced below its paid amount.';
    end if;
  end if;
  new.balance_due := greatest(0,coalesce(new.total,0)-coalesce(new.amount_paid,0));
  if coalesce(new.total,0)>0 and coalesce(new.amount_paid,0)>=new.total then
    new.status := 'Paid';
  elsif coalesce(new.amount_paid,0)>0 and new.status not in ('Cancelled') then
    new.status := 'Partially Paid';
  elsif new.status in ('Paid','Partially Paid') then
    new.status := 'Draft';
  end if;
  return new;
end $$;
drop trigger if exists invoices_guard_paid_totals on public.invoices;
create trigger invoices_guard_paid_totals
before insert or update on public.invoices
for each row execute function public.guard_invoice_paid_totals();

-- Record submission of every newly created payment in the immutable event log.
create or replace function public.log_new_payment_submission()
returns trigger language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if new.verification_status = 'pending_verification' then
    insert into public.payment_verification_events(
      business_owner_id,payment_id,event_type,previous_status,new_status,reason,actor_user_id
    ) values (
      new.owner_id,new.id,'submitted',null,'pending_verification',
      'Payment recorded and awaiting Owner verification.',auth.uid()
    );
  end if;
  return new;
end $$;
drop trigger if exists payments_log_submission on public.payments;
create trigger payments_log_submission
after insert on public.payments
for each row execute function public.log_new_payment_submission();

-- Invoice sale links may only be changed by the Owner RPC. Linked invoices
-- cannot be deleted; cancel them with a documented reason instead.
create or replace function public.guard_invoice_commission_link()
returns trigger language plpgsql set search_path = public, pg_temp
as $$
begin
  if tg_op='DELETE' then
    if old.sales_partner_lead_id is not null then
      raise exception 'Invoices linked to a commission sale cannot be deleted. Cancel the invoice and retain its audit trail.';
    end if;
    return old;
  end if;
  if new.sales_partner_lead_id is distinct from old.sales_partner_lead_id
     and current_setting('kasitu.financial_rpc',true) is distinct from 'on' then
    raise exception 'Commission invoice links must be changed through the Owner-controlled workflow.';
  end if;
  return new;
end $$;
drop trigger if exists invoices_guard_commission_link on public.invoices;
create trigger invoices_guard_commission_link
before update or delete on public.invoices
for each row execute function public.guard_invoice_commission_link();

-- A payment may not be edited after verification. Verification fields are RPC-only.
create or replace function public.guard_payment_verification_fields()
returns trigger language plpgsql set search_path = public, pg_temp as $$
begin
  if (new.verification_status is distinct from old.verification_status
      or new.verified_at is distinct from old.verified_at
      or new.verified_by is distinct from old.verified_by)
     and current_setting('kasitu.financial_rpc', true) is distinct from 'on' then
    raise exception 'Payment verification is Owner-controlled.';
  end if;
  if new.amount is distinct from old.amount
     or new.invoice_id is distinct from old.invoice_id
     or new.owner_id is distinct from old.owner_id
     or new.payment_number is distinct from old.payment_number
     or new.payment_date is distinct from old.payment_date then
    raise exception 'Recorded payment details are immutable. Reject and record a corrected payment, or reverse a verified payment.';
  end if;
  return new;
end $$;
drop trigger if exists payments_guard_verification_fields on public.payments;
create trigger payments_guard_verification_fields
before update on public.payments
for each row execute function public.guard_payment_verification_fields();

-- Owner configures financial terms for a lead. Existing legacy commission columns
-- are intentionally not used as the source of truth.
create or replace function public.configure_sales_partner_commission(
  p_sales_partner_lead_id uuid,
  p_original_service_price numeric,
  p_client_discount numeric,
  p_vat_excluded numeric,
  p_pass_through_excluded numeric,
  p_release_preference text,
  p_exceptional_rate numeric default null,
  p_exceptional_rate_reason text default null
)
returns void
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_owner uuid := public.current_business_owner_id();
  v_salesperson uuid;
  v_existing_first_collection timestamptz;
begin
  if v_owner is null or public.current_business_role() <> 'owner' then
    raise exception 'Only the Owner can configure commission terms.';
  end if;
  if p_original_service_price <= 0 or p_client_discount < 0
     or p_client_discount >= p_original_service_price
     or p_vat_excluded < 0 or p_pass_through_excluded < 0
     or p_vat_excluded + p_pass_through_excluded >= p_original_service_price - p_client_discount then
    raise exception 'Enter valid original price, discount, VAT and pass-through amounts.';
  end if;
  if p_release_preference not in ('per_verified_instalment','after_all_invoices_paid') then
    raise exception 'Choose a valid commission release preference.';
  end if;
  if p_exceptional_rate is not null and p_exceptional_rate not in (14.00) then
    raise exception 'Only the Owner-approved 14% exception may override the standard tier.';
  end if;
  if p_exceptional_rate = 14.00 and nullif(trim(coalesce(p_exceptional_rate_reason,'')),'') is null then
    raise exception 'A written reason is required for a 14% commission exception.';
  end if;
  select salesperson_id into v_salesperson
  from public.sales_partner_leads
  where id = p_sales_partner_lead_id and manager_id = v_owner
  for update;
  if not found then raise exception 'Sales-partner lead not found in this business.'; end if;
  select first_eligible_collection_at into v_existing_first_collection
  from public.sales_partner_commission_setup
  where sales_partner_lead_id = p_sales_partner_lead_id
  for update;
  if v_existing_first_collection is not null then
    raise exception 'Commission terms are locked after the first eligible collection. Use an audited correction workflow.';
  end if;
  insert into public.sales_partner_commission_setup(
    sales_partner_lead_id,business_owner_id,original_service_price,client_discount,
    vat_excluded,pass_through_excluded,release_preference,approved_rate,
    exceptional_rate_reason,configured_by,configured_at
  ) values (
    p_sales_partner_lead_id,v_owner,p_original_service_price,p_client_discount,
    p_vat_excluded,p_pass_through_excluded,p_release_preference,p_exceptional_rate,
    nullif(trim(coalesce(p_exceptional_rate_reason,'')),''),auth.uid(),now()
  )
  on conflict (sales_partner_lead_id) do update set
    original_service_price = excluded.original_service_price,
    client_discount = excluded.client_discount,
    vat_excluded = excluded.vat_excluded,
    pass_through_excluded = excluded.pass_through_excluded,
    release_preference = excluded.release_preference,
    approved_rate = excluded.approved_rate,
    exceptional_rate_reason = excluded.exceptional_rate_reason,
    configured_by = excluded.configured_by,
    configured_at = excluded.configured_at
  where public.sales_partner_commission_setup.first_eligible_collection_at is null;
end $$;

-- Explicitly link an invoice to a sale. All linked invoices share one release preference.
create or replace function public.link_invoice_to_sales_partner_lead(
  p_invoice_id uuid,
  p_sales_partner_lead_id uuid
)
returns void language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_owner uuid := public.current_business_owner_id();
begin
  if v_owner is null or public.current_business_role() <> 'owner' then
    raise exception 'Only the Owner can link an invoice to a commission sale.';
  end if;
  if not exists (
    select 1 from public.sales_partner_commission_setup s
    where s.sales_partner_lead_id = p_sales_partner_lead_id
      and s.business_owner_id = v_owner
  ) then raise exception 'Configure the sale financial terms before linking invoices.'; end if;
  if exists(select 1 from public.sales_partner_commission_setup s
    where s.sales_partner_lead_id=p_sales_partner_lead_id
      and s.business_owner_id=v_owner and s.invoice_set_finalized_at is not null) then
    raise exception 'The invoice set is finalised. Reopen it through an audited Owner correction before adding invoices.';
  end if;
  perform 1 from public.invoices where id=p_invoice_id and owner_id=v_owner for update;
  if not found then raise exception 'Invoice not found in this business.'; end if;
  if exists(select 1 from public.invoices where id=p_invoice_id
            and sales_partner_lead_id is not null
            and sales_partner_lead_id <> p_sales_partner_lead_id) then
    raise exception 'Invoice is already linked to another sale. Use an audited correction workflow.';
  end if;
  perform set_config('kasitu.financial_rpc','on',true);
  update public.invoices
  set sales_partner_lead_id = p_sales_partner_lead_id
  where id = p_invoice_id and owner_id = v_owner;
  if not found then raise exception 'Invoice not found in this business.'; end if;
end $$;

-- Owner-only payment verification. Only new payments created after cutover can
-- be verified. Historical payment rows remain legacy_excluded.
create or replace function public.verify_business_payment(
  p_payment_id uuid,
  p_approved boolean,
  p_reason text default null
)
returns void language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_owner uuid := public.current_business_owner_id();
  v_payment public.payments%rowtype;
  v_cutover timestamptz;
  v_new_status text;
begin
  if v_owner is null or public.current_business_role() <> 'owner' then
    raise exception 'Only the Owner can verify or reject payments.';
  end if;
  select cutover_at into v_cutover
  from public.financial_control_settings where business_owner_id = v_owner;
  if v_cutover is null then raise exception 'Financial controls have not been activated for this business.'; end if;
  select * into v_payment from public.payments
  where id = p_payment_id and owner_id = v_owner
  for update;
  if not found then raise exception 'Payment not found.'; end if;
  if v_payment.verification_status <> 'pending_verification' then
    raise exception 'Only pending payments can be verified or rejected.';
  end if;
  if v_payment.created_at < v_cutover then
    raise exception 'Payments recorded before financial cutover are excluded.';
  end if;
  v_new_status := case when p_approved then 'verified' else 'rejected' end;
  perform set_config('kasitu.financial_rpc','on',true);
  update public.payments
  set verification_status = v_new_status,
      verified_at = case when p_approved then now() else null end,
      verified_by = case when p_approved then auth.uid() else null end,
      verification_note = nullif(trim(coalesce(p_reason,'')),'')
  where id = p_payment_id;

  insert into public.payment_verification_events(
    business_owner_id,payment_id,event_type,previous_status,new_status,reason,actor_user_id
  ) values (
    v_owner,p_payment_id,case when p_approved then 'verified' else 'rejected' end,
    'pending_verification',v_new_status,nullif(trim(coalesce(p_reason,'')),''),auth.uid()
  );

  if p_approved and v_payment.invoice_id is not null then
    if not exists (
      select 1 from public.invoices i
      where i.id = v_payment.invoice_id and i.owner_id = v_owner
        and coalesce(i.status,'') <> 'Cancelled'
        and coalesce(i.amount_paid,0) + v_payment.amount <= coalesce(i.total,0)
    ) then
      raise exception 'Verified payment would exceed the remaining invoice balance or invoice is cancelled.';
    end if;
    update public.invoices
    set amount_paid = coalesce(amount_paid,0) + v_payment.amount,
        balance_due = greatest(0,coalesce(total,0) - (coalesce(amount_paid,0) + v_payment.amount)),
        status = case
          when greatest(0,coalesce(total,0) - (coalesce(amount_paid,0) + v_payment.amount)) = 0 then 'Paid'
          else 'Partially Paid'
        end
    where id = v_payment.invoice_id and owner_id = v_owner;
  end if;
end $$;

-- Reverse a verified payment without deleting its record. If it has already
-- been allocated to commission, block the payment reversal until the Owner
-- performs a linked commission correction; never silently leave earned value.
create or replace function public.reverse_verified_business_payment(
  p_payment_id uuid,
  p_reason text
)
returns void language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_owner uuid := public.current_business_owner_id();
  v_payment public.payments%rowtype;
begin
  if v_owner is null or public.current_business_role() <> 'owner' then
    raise exception 'Only the Owner can reverse a verified payment.';
  end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'A reason is required to reverse a payment.';
  end if;
  select * into v_payment from public.payments
  where id=p_payment_id and owner_id=v_owner for update;
  if not found then raise exception 'Payment not found.'; end if;
  if v_payment.verification_status <> 'verified' then
    raise exception 'Only verified payments can be reversed.';
  end if;
  if exists(select 1 from public.commission_collection_allocations
    where payment_id=p_payment_id) then
    raise exception 'This payment has commission allocations. Complete a linked commission reversal first; no financial entries have been changed.';
  end if;
  if v_payment.invoice_id is not null then
    perform 1 from public.invoices
    where id=v_payment.invoice_id and owner_id=v_owner for update;
    if not found then raise exception 'Linked invoice not found.'; end if;
    if coalesce((select amount_paid from public.invoices where id=v_payment.invoice_id),0) < v_payment.amount then
      raise exception 'Invoice paid total is lower than this payment. Owner review is required.';
    end if;
    perform set_config('kasitu.financial_rpc','on',true);
    update public.invoices
    set amount_paid=greatest(0,coalesce(amount_paid,0)-v_payment.amount),
        balance_due=greatest(0,coalesce(total,0)-(greatest(0,coalesce(amount_paid,0)-v_payment.amount))),
        status=case
          when greatest(0,coalesce(total,0)-(greatest(0,coalesce(amount_paid,0)-v_payment.amount)))=0 then 'Paid'
          when greatest(0,coalesce(amount_paid,0)-v_payment.amount)>0 then 'Partially Paid'
          else 'Sent'
        end
    where id=v_payment.invoice_id and owner_id=v_owner;
  end if;
  perform set_config('kasitu.financial_rpc','on',true);
  update public.payments
  set verification_status='reversed',
      verification_note=concat_ws(E'\n',nullif(verification_note,''),'Reversal: '||trim(p_reason))
  where id=p_payment_id;
  insert into public.payment_verification_events(
    business_owner_id,payment_id,event_type,previous_status,new_status,reason,actor_user_id
  ) values(v_owner,p_payment_id,'reversed','verified','reversed',trim(p_reason),auth.uid());
end $$;

-- Allocate verified payment value to the eligible service portion only.
-- Advisory locks serialize both per-sale and per-payment caps.
create or replace function public.allocate_verified_commission_collection(
  p_sales_partner_lead_id uuid,
  p_payment_id uuid,
  p_invoice_id uuid,
  p_eligible_service_amount numeric
)
returns uuid language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_owner uuid := public.current_business_owner_id();
  v_payment public.payments%rowtype;
  v_setup public.sales_partner_commission_setup%rowtype;
  v_lead public.sales_partner_leads%rowtype;
  v_cutover timestamptz;
  v_sale_allocated numeric(12,2);
  v_payment_allocated numeric(12,2);
  v_rate numeric(5,2);
  v_month_start timestamptz;
  v_qualifying_count integer;
  v_allocation_id uuid;
  v_commission_amount numeric(12,2);
  v_released numeric(12,2);
  v_invoices_paid boolean;
begin
  if v_owner is null or public.current_business_role() <> 'owner' then
    raise exception 'Only the Owner can allocate commission collections.';
  end if;
  if p_eligible_service_amount <= 0 then raise exception 'Allocation must be greater than zero.'; end if;

  select cutover_at into v_cutover
  from public.financial_control_settings where business_owner_id = v_owner;
  if v_cutover is null then raise exception 'Financial controls have not been activated.'; end if;

  select * into v_payment from public.payments
  where id = p_payment_id and owner_id = v_owner
  for update;
  if not found or v_payment.verification_status <> 'verified'
     or v_payment.verified_at < v_cutover then
    raise exception 'Only newly verified payments can be allocated.';
  end if;
  if v_payment.invoice_id is distinct from p_invoice_id then
    raise exception 'Allocation invoice must match the payment invoice.';
  end if;

  select * into v_lead from public.sales_partner_leads
  where id = p_sales_partner_lead_id and manager_id = v_owner
  for update;
  if not found then raise exception 'Sales-partner lead not found.'; end if;
  if v_lead.status <> 'Won' then raise exception 'Only Won sales can earn commission.'; end if;
  select * into v_setup from public.sales_partner_commission_setup
  where sales_partner_lead_id = p_sales_partner_lead_id and business_owner_id = v_owner
  for update;
  if not found then raise exception 'Owner must configure the sale financial terms first.'; end if;

  if not exists (
    select 1 from public.invoices
    where id = p_invoice_id and owner_id = v_owner
      and sales_partner_lead_id = p_sales_partner_lead_id
  ) then raise exception 'Invoice is not linked to this sale.'; end if;

  perform pg_advisory_xact_lock(hashtext(p_sales_partner_lead_id::text));
  perform pg_advisory_xact_lock(hashtext(p_payment_id::text));

  select coalesce(sum(eligible_service_amount),0) into v_sale_allocated
  from public.commission_collection_allocations
  where sales_partner_lead_id = p_sales_partner_lead_id;
  if v_sale_allocated + p_eligible_service_amount > v_setup.payable_collection_amount then
    raise exception 'Allocation exceeds the discounted eligible service amount remaining.';
  end if;

  select coalesce(sum(eligible_service_amount),0) into v_payment_allocated
  from public.commission_collection_allocations
  where payment_id = p_payment_id;
  if v_payment_allocated + p_eligible_service_amount > v_payment.amount then
    raise exception 'Allocation exceeds the verified payment amount remaining.';
  end if;

  insert into public.commission_collection_allocations(
    business_owner_id,sales_partner_lead_id,payment_id,invoice_id,
    eligible_service_amount,allocated_by
  ) values (
    v_owner,p_sales_partner_lead_id,p_payment_id,p_invoice_id,
    p_eligible_service_amount,auth.uid()
  ) returning id into v_allocation_id;

  if v_setup.first_eligible_collection_at is null then
    if v_setup.approved_rate = 14.00 then
      v_rate := 14.00;
    else
      v_month_start := date_trunc('month',now() at time zone 'Africa/Johannesburg')
                       at time zone 'Africa/Johannesburg';
      perform pg_advisory_xact_lock(hashtext(v_lead.salesperson_id::text || to_char(v_month_start,'YYYY-MM')));
      select count(*) into v_qualifying_count
      from public.sales_partner_commission_setup s
      join public.sales_partner_leads l on l.id=s.sales_partner_lead_id
      where l.salesperson_id = v_lead.salesperson_id
        and s.business_owner_id = v_owner
        and s.first_eligible_collection_at >= v_month_start
        and s.first_eligible_collection_at < v_month_start + interval '1 month';
      v_rate := case when v_qualifying_count >= 4 then 13.00 else 12.30 end;
    end if;
    update public.sales_partner_commission_setup
    set first_eligible_collection_at = now()
    where sales_partner_lead_id = p_sales_partner_lead_id;
  else
    v_rate := coalesce(v_setup.approved_rate,12.30);
    if v_setup.approved_rate is null then
      -- The rate is fixed on first qualifying collection and stored in the first accrual.
      select commission_rate into v_rate
      from public.commission_ledger_entries
      where sales_partner_lead_id = p_sales_partner_lead_id
        and entry_type = 'accrual'
      order by created_at limit 1;
    end if;
  end if;

  v_commission_amount := round(
    v_setup.commission_basis_amount * v_rate / 100
    * (p_eligible_service_amount / v_setup.payable_eligible_service_amount), 2
  );

  insert into public.commission_ledger_entries(
    business_owner_id,sales_partner_lead_id,salesperson_id,allocation_id,
    entry_type,amount,commission_rate,actor_user_id,
    metadata
  ) values (
    v_owner,p_sales_partner_lead_id,v_lead.salesperson_id,v_allocation_id,
    'accrual',v_commission_amount,v_rate,auth.uid(),
    jsonb_build_object('eligible_service_amount',p_eligible_service_amount,
      'original_service_price',v_setup.original_service_price,
      'commission_basis',v_setup.commission_basis_amount,
      'vat_excluded',v_setup.vat_excluded,
      'pass_through_excluded',v_setup.pass_through_excluded,
      'client_discount',v_setup.client_discount,
      'payable_eligible_service_amount',v_setup.payable_eligible_service_amount)
  );

  if v_setup.release_preference = 'per_verified_instalment' then
    insert into public.commission_ledger_entries(
      business_owner_id,sales_partner_lead_id,salesperson_id,allocation_id,
      entry_type,amount,commission_rate,actor_user_id
    ) values (v_owner,p_sales_partner_lead_id,v_lead.salesperson_id,v_allocation_id,
      'release',v_commission_amount,v_rate,auth.uid());
  else
    perform public.release_commission_if_eligible(p_sales_partner_lead_id);
  end if;

  return v_allocation_id;
end $$;

-- Release only after the Owner finalises the complete invoice set and every
-- non-cancelled invoice linked to that sale has a zero balance.
create or replace function public.release_commission_if_eligible(
  p_sales_partner_lead_id uuid
)
returns numeric language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_owner uuid := public.current_business_owner_id();
  v_setup public.sales_partner_commission_setup%rowtype;
  v_salesperson uuid;
  v_accrued numeric(12,2);
  v_released numeric(12,2);
  v_to_release numeric(12,2);
begin
  if v_owner is null or public.current_business_role() <> 'owner' then
    raise exception 'Only the Owner can release commission.';
  end if;
  perform pg_advisory_xact_lock(hashtext(p_sales_partner_lead_id::text));
  select * into v_setup from public.sales_partner_commission_setup
  where sales_partner_lead_id=p_sales_partner_lead_id
    and business_owner_id=v_owner for update;
  if not found then raise exception 'Commission terms not configured.'; end if;
  if v_setup.release_preference <> 'after_all_invoices_paid'
     or v_setup.invoice_set_finalized_at is null then
    return 0;
  end if;
  if not exists (
    select 1 from public.invoices
    where owner_id=v_owner and sales_partner_lead_id=p_sales_partner_lead_id
      and status <> 'Cancelled'
  ) then return 0; end if;
  if exists (
    select 1 from public.invoices
    where owner_id=v_owner and sales_partner_lead_id=p_sales_partner_lead_id
      and status <> 'Cancelled'
      and coalesce(balance_due,0) > 0
  ) then return 0; end if;
  select salesperson_id into v_salesperson from public.sales_partner_leads
  where id=p_sales_partner_lead_id and manager_id=v_owner;
  if not found then raise exception 'Sale not found.'; end if;
  select greatest(0,
    (select coalesce(sum(amount),0) from public.commission_ledger_entries where sales_partner_lead_id=p_sales_partner_lead_id and entry_type in ('accrual','adjustment'))
    -
    (select coalesce(sum(amount),0) from public.commission_ledger_entries where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='reversal')
  ) into v_accrued;
  select greatest(0,
    (select coalesce(sum(amount),0) from public.commission_ledger_entries where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='release')
    -
    (select coalesce(sum(amount),0) from public.commission_ledger_entries where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='reversal')
  ) into v_released;
  v_to_release := greatest(0,v_accrued-v_released);
  if v_to_release > 0 then
    insert into public.commission_ledger_entries(
      business_owner_id,sales_partner_lead_id,salesperson_id,entry_type,amount,
      commission_rate,actor_user_id,metadata
    ) values(
      v_owner,p_sales_partner_lead_id,v_salesperson,'release',v_to_release,
      (select commission_rate from public.commission_ledger_entries
       where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='accrual'
       order by created_at limit 1),
      auth.uid(),jsonb_build_object('release_preference','after_all_invoices_paid',
        'invoice_set_finalized_at',v_setup.invoice_set_finalized_at)
    );
  end if;
  return v_to_release;
end $$;

create or replace function public.finalize_sales_partner_invoice_set(
  p_sales_partner_lead_id uuid
)
returns numeric language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_owner uuid := public.current_business_owner_id();
begin
  if v_owner is null or public.current_business_role() <> 'owner' then
    raise exception 'Only the Owner can finalise a sale invoice set.';
  end if;
  perform pg_advisory_xact_lock(hashtext(p_sales_partner_lead_id::text));
  if not exists(select 1 from public.sales_partner_commission_setup
    where sales_partner_lead_id=p_sales_partner_lead_id
      and business_owner_id=v_owner
      and release_preference='after_all_invoices_paid') then
    raise exception 'Sale is not configured for release after all invoices are paid.';
  end if;
  if not exists(select 1 from public.invoices
    where owner_id=v_owner and sales_partner_lead_id=p_sales_partner_lead_id
      and status <> 'Cancelled') then
    raise exception 'Link at least one invoice before finalising the invoice set.';
  end if;
  update public.sales_partner_commission_setup
  set invoice_set_finalized_at=coalesce(invoice_set_finalized_at,now())
  where sales_partner_lead_id=p_sales_partner_lead_id and business_owner_id=v_owner;
  return public.release_commission_if_eligible(p_sales_partner_lead_id);
end $$;

-- Approval and payout are distinct Owner-only ledger events.
create or replace function public.approve_sales_partner_commission(
  p_sales_partner_lead_id uuid,
  p_amount numeric,
  p_reference text default null
)
returns uuid language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_owner uuid := public.current_business_owner_id();
  v_salesperson uuid;
  v_released numeric(12,2);
  v_approved numeric(12,2);
  v_id uuid;
begin
  if v_owner is null or public.current_business_role() <> 'owner' then raise exception 'Only the Owner can approve commission.'; end if;
  if p_amount <= 0 then raise exception 'Approval amount must be greater than zero.'; end if;
  perform pg_advisory_xact_lock(hashtext(p_sales_partner_lead_id::text));
  select salesperson_id into v_salesperson from public.sales_partner_leads
  where id=p_sales_partner_lead_id and manager_id=v_owner;
  if not found then raise exception 'Sale not found.'; end if;
  select greatest(0,
    (select coalesce(sum(amount),0) from public.commission_ledger_entries where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='release')
    -
    (select coalesce(sum(amount),0) from public.commission_ledger_entries where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='reversal')
  ) into v_released;
  select coalesce(sum(amount),0) into v_approved from public.commission_ledger_entries
  where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='approval';
  if p_amount > v_released-v_approved then raise exception 'Approval exceeds released commission not yet approved.'; end if;
  insert into public.commission_ledger_entries(
    business_owner_id,sales_partner_lead_id,salesperson_id,entry_type,amount,
    reference,actor_user_id
  ) values (v_owner,p_sales_partner_lead_id,v_salesperson,'approval',p_amount,
    nullif(trim(coalesce(p_reference,'')),''),auth.uid())
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.record_sales_partner_commission_payout(
  p_sales_partner_lead_id uuid,
  p_amount numeric,
  p_method text,
  p_reference text
)
returns uuid language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_owner uuid := public.current_business_owner_id();
  v_salesperson uuid;
  v_approved numeric(12,2);
  v_paid numeric(12,2);
  v_id uuid;
begin
  if v_owner is null or public.current_business_role() <> 'owner' then raise exception 'Only the Owner can record commission payouts.'; end if;
  if p_amount <= 0 or nullif(trim(coalesce(p_method,'')),'') is null
     or nullif(trim(coalesce(p_reference,'')),'') is null then
    raise exception 'Enter a valid payout amount, method and reference.';
  end if;
  perform pg_advisory_xact_lock(hashtext(p_sales_partner_lead_id::text));
  select salesperson_id into v_salesperson from public.sales_partner_leads
  where id=p_sales_partner_lead_id and manager_id=v_owner;
  if not found then raise exception 'Sale not found.'; end if;
  select coalesce(sum(amount),0) into v_approved from public.commission_ledger_entries
  where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='approval';
  select coalesce(sum(amount),0) into v_paid from public.commission_ledger_entries
  where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='payout';
  if p_amount > v_approved-v_paid then raise exception 'Payout exceeds approved unpaid commission.'; end if;
  insert into public.commission_ledger_entries(
    business_owner_id,sales_partner_lead_id,salesperson_id,entry_type,amount,
    method,reference,actor_user_id
  ) values (v_owner,p_sales_partner_lead_id,v_salesperson,'payout',p_amount,
    trim(p_method),trim(p_reference),auth.uid())
  returning id into v_id;
  return v_id;
end $$;

-- Commission reversal/adjustment events are separate from approval and payout.
create or replace function public.record_sales_partner_commission_adjustment(
  p_sales_partner_lead_id uuid,
  p_entry_type text,
  p_amount numeric,
  p_reason text,
  p_reference text default null
)
returns uuid language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_owner uuid := public.current_business_owner_id();
  v_salesperson uuid;
  v_accrued numeric(12,2);
  v_released numeric(12,2);
  v_approved numeric(12,2);
  v_paid numeric(12,2);
  v_setup public.sales_partner_commission_setup%rowtype;
  v_id uuid;
begin
  if v_owner is null or public.current_business_role()<>'owner' then
    raise exception 'Only the Owner can record commission adjustments.';
  end if;
  if p_entry_type not in ('reversal','adjustment') or p_amount<=0
     or nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Choose a valid adjustment type, positive amount and written reason.';
  end if;
  perform pg_advisory_xact_lock(hashtext(p_sales_partner_lead_id::text));
  select salesperson_id into v_salesperson from public.sales_partner_leads
  where id=p_sales_partner_lead_id and manager_id=v_owner;
  if not found then raise exception 'Sale not found.'; end if;
  select * into v_setup from public.sales_partner_commission_setup
  where sales_partner_lead_id=p_sales_partner_lead_id and business_owner_id=v_owner
  for update;
  if not found then raise exception 'Commission terms are not configured.'; end if;
  select greatest(0,
    (select coalesce(sum(amount),0) from public.commission_ledger_entries where sales_partner_lead_id=p_sales_partner_lead_id and entry_type in ('accrual','adjustment'))
    -
    (select coalesce(sum(amount),0) from public.commission_ledger_entries where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='reversal')
  ) into v_accrued;
  select greatest(0,
    (select coalesce(sum(amount),0) from public.commission_ledger_entries where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='release')
    -
    (select coalesce(sum(amount),0) from public.commission_ledger_entries where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='reversal')
  ) into v_released;
  select coalesce(sum(amount),0) into v_approved from public.commission_ledger_entries
  where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='approval';
  select coalesce(sum(amount),0) into v_paid from public.commission_ledger_entries
  where sales_partner_lead_id=p_sales_partner_lead_id and entry_type='payout';
  if p_amount > greatest(0,v_accrued-v_paid) then
    raise exception 'Adjustment exceeds the commission balance not yet paid.';
  end if;
  if p_entry_type='reversal' and p_amount > greatest(0,v_released-v_approved) then
    raise exception 'Reversal cannot reduce commission already approved. Complete a separately authorised approval correction first.';
  end if;
  insert into public.commission_ledger_entries(
    business_owner_id,sales_partner_lead_id,salesperson_id,entry_type,amount,
    reference,reason,actor_user_id
  ) values(v_owner,p_sales_partner_lead_id,v_salesperson,p_entry_type,p_amount,
    nullif(trim(coalesce(p_reference,'')),''),trim(p_reason),auth.uid())
  returning id into v_id;
  if p_entry_type='adjustment' then
    if v_setup.release_preference='per_verified_instalment' then
      insert into public.commission_ledger_entries(
        business_owner_id,sales_partner_lead_id,salesperson_id,entry_type,amount,
        commission_rate,reason,actor_user_id,metadata
      ) values(v_owner,p_sales_partner_lead_id,v_salesperson,'release',p_amount,
        coalesce(v_setup.approved_rate,12.30),'Release of Owner adjustment: '||trim(p_reason),
        auth.uid(),jsonb_build_object('adjustment_entry_id',v_id));
    else
      perform public.release_commission_if_eligible(p_sales_partner_lead_id);
    end if;
  end if;
  return v_id;
end $$;
revoke all on function public.record_sales_partner_commission_adjustment(uuid,text,numeric,text,text) from public;
grant execute on function public.record_sales_partner_commission_adjustment(uuid,text,numeric,text,text) to authenticated;

-- Owner-controlled Manager module grants. An unconfigured module defaults to read-only.
create or replace function public.set_business_module_permission(
  p_member_user_id uuid,
  p_module text,
  p_can_write boolean
)
returns void language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_owner uuid := public.current_business_owner_id();
begin
  if v_owner is null or public.current_business_role() <> 'owner' then
    raise exception 'Only the Owner can change Manager permissions.';
  end if;
  if p_module not in ('clients','leads','quotations','invoices','payments','projects','maintenance','expenses','documents') then
    raise exception 'Invalid business module.';
  end if;
  if not exists (
    select 1 from public.business_members
    where user_id=p_member_user_id and business_owner_id=v_owner
      and role='manager' and status='active'
  ) then raise exception 'Select an active Manager in this business.'; end if;
  insert into public.business_module_permissions(
    business_owner_id,member_user_id,module,can_write,updated_by,updated_at
  ) values(v_owner,p_member_user_id,p_module,p_can_write,auth.uid(),now())
  on conflict (business_owner_id,member_user_id,module) do update
    set can_write=excluded.can_write,updated_by=excluded.updated_by,updated_at=now();
end $$;

revoke all on function public.set_business_module_permission(uuid,text,boolean) from public;
grant execute on function public.set_business_module_permission(uuid,text,boolean) to authenticated;

-- Owner activates the financial system exactly once at cutover.
create or replace function public.activate_financial_controls()
returns timestamptz language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_owner uuid := public.current_business_owner_id(); v_cutover timestamptz;
begin
  if v_owner is null or public.current_business_role() <> 'owner' then raise exception 'Only the Owner can activate financial controls.'; end if;
  insert into public.financial_control_settings(business_owner_id,cutover_at)
  values(v_owner,now())
  on conflict (business_owner_id) do update
    set cutover_at=coalesce(public.financial_control_settings.cutover_at,excluded.cutover_at),
        updated_at=now()
  returning cutover_at into v_cutover;
  return v_cutover;
end $$;

-- Activity log visibility is read-only for all active business members.
drop policy if exists "business_activity_select_owner" on public.business_activity_log;
drop policy if exists business_activity_read_business on public.business_activity_log;
create policy business_activity_read_business on public.business_activity_log
for select to authenticated
using (business_owner_id = public.current_business_owner_id());

-- Revoke direct execution from PUBLIC; expose only intended RPCs to authenticated users.
revoke all on function public.configure_sales_partner_commission(uuid,numeric,numeric,numeric,numeric,text,numeric,text) from public;
revoke all on function public.link_invoice_to_sales_partner_lead(uuid,uuid) from public;
revoke all on function public.verify_business_payment(uuid,boolean,text) from public;
revoke all on function public.reverse_verified_business_payment(uuid,text) from public;
revoke all on function public.allocate_verified_commission_collection(uuid,uuid,uuid,numeric) from public;
revoke all on function public.approve_sales_partner_commission(uuid,numeric,text) from public;
revoke all on function public.record_sales_partner_commission_payout(uuid,numeric,text,text) from public;
revoke all on function public.activate_financial_controls() from public;
revoke all on function public.release_commission_if_eligible(uuid) from public;
revoke all on function public.finalize_sales_partner_invoice_set(uuid) from public;
grant execute on function public.finalize_sales_partner_invoice_set(uuid) to authenticated;


grant execute on function public.configure_sales_partner_commission(uuid,numeric,numeric,numeric,numeric,text,numeric,text) to authenticated;
grant execute on function public.link_invoice_to_sales_partner_lead(uuid,uuid) to authenticated;
grant execute on function public.verify_business_payment(uuid,boolean,text) to authenticated;
grant execute on function public.reverse_verified_business_payment(uuid,text) to authenticated;
grant execute on function public.allocate_verified_commission_collection(uuid,uuid,uuid,numeric) to authenticated;
grant execute on function public.approve_sales_partner_commission(uuid,numeric,text) to authenticated;
grant execute on function public.record_sales_partner_commission_payout(uuid,numeric,text,text) to authenticated;
grant execute on function public.activate_financial_controls() to authenticated;
-- release_commission_if_eligible is an internal helper called only by Owner RPCs.

commit;

-- NOTE FOR PHASE 2:
-- Frontend must remove editable invoice amount_paid; add Owner verification queue;
-- expose Owner-only sale setup, invoice linking, allocation, approval and payout RPCs;
-- show ledger totals (accrued, released, approved, paid, outstanding) from ledger entries.
-- Never use legacy sales_partner_leads.commission_status/commission_amount as truth.
