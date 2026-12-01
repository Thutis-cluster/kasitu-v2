-- KASITU Webs: allocate collected client service revenue to sales-partner leads.
-- Run ONLY after reviewing in staging. Does not modify existing payments, invoices, or commissions.
-- Eligible amount must be the service-revenue portion actually received, excluding VAT/pass-through costs.
begin;
create table if not exists public.sales_partner_commission_collections (
  id uuid primary key default gen_random_uuid(),
  manager_id uuid not null references auth.users(id) on delete cascade,
  sales_partner_lead_id uuid not null references public.sales_partner_leads(id) on delete restrict,
  payment_id uuid not null references public.payments(id) on delete restrict,
  allocated_service_amount numeric(12,2) not null check (allocated_service_amount > 0),
  allocation_date date not null default current_date,
  allocation_reference text,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists sp_commission_collections_manager_idx on public.sales_partner_commission_collections(manager_id, allocation_date desc);
create index if not exists sp_commission_collections_lead_idx on public.sales_partner_commission_collections(sales_partner_lead_id, allocation_date);
create index if not exists sp_commission_collections_payment_idx on public.sales_partner_commission_collections(payment_id);
alter table public.sales_partner_commission_collections enable row level security;
drop policy if exists sp_commission_collections_owner_read on public.sales_partner_commission_collections;
create policy sp_commission_collections_owner_read on public.sales_partner_commission_collections for select to authenticated using (manager_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='owner'));
drop policy if exists sp_commission_collections_owner_insert on public.sales_partner_commission_collections;
create policy sp_commission_collections_owner_insert on public.sales_partner_commission_collections for insert to authenticated with check (manager_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='owner'));
drop policy if exists sp_commission_collections_owner_update on public.sales_partner_commission_collections;
create policy sp_commission_collections_owner_update on public.sales_partner_commission_collections for update to authenticated using (manager_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='owner')) with check (manager_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='owner'));
drop policy if exists sp_commission_collections_owner_delete on public.sales_partner_commission_collections;
create policy sp_commission_collections_owner_delete on public.sales_partner_commission_collections for delete to authenticated using (manager_id=auth.uid() and exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='owner'));
create or replace function public.validate_sales_partner_collection_allocation()
returns trigger language plpgsql as $$
declare
  v_lead_manager uuid;
  v_payment_owner uuid;
  v_payment_total numeric(12,2);
  v_existing_alloc numeric(12,2);
begin
  select manager_id into v_lead_manager from public.sales_partner_leads where id=new.sales_partner_lead_id;
  select owner_id, amount into v_payment_owner, v_payment_total from public.payments where id=new.payment_id;
  if v_lead_manager is null or v_lead_manager <> new.manager_id then raise exception 'Allocation manager does not match partner lead.'; end if;
  if v_payment_owner is null or v_payment_owner <> new.manager_id then raise exception 'Payment must belong to the same KASITU manager.'; end if;
  if new.allocated_service_amount > v_payment_total then raise exception 'Allocation cannot exceed payment amount.'; end if;
  select coalesce(sum(allocated_service_amount),0) into v_existing_alloc from public.sales_partner_commission_collections where payment_id=new.payment_id and id <> coalesce(new.id,'00000000-0000-0000-0000-000000000000'::uuid);
  if v_existing_alloc + new.allocated_service_amount > v_payment_total then raise exception 'Total allocations cannot exceed payment amount.'; end if;
  return new;
end $$;
drop trigger if exists validate_sp_collection_allocation_trigger on public.sales_partner_commission_collections;
create trigger validate_sp_collection_allocation_trigger before insert or update on public.sales_partner_commission_collections for each row execute function public.validate_sales_partner_collection_allocation();
drop trigger if exists sp_collection_set_updated_at on public.sales_partner_commission_collections;
create trigger sp_collection_set_updated_at before update on public.sales_partner_commission_collections for each row execute function public.set_updated_at();
comment on table public.sales_partner_commission_collections is 'Owner-entered allocations linking actual client payment records to eligible sales-partner service revenue. Amounts exclude VAT and pass-through expenses.';
comment on column public.sales_partner_commission_collections.allocated_service_amount is 'Eligible service-revenue amount collected and allocated from this payment; excludes VAT and separately identified pass-through costs.';
commit;