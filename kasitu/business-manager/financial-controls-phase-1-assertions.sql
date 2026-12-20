-- KASITU Webs Financial Controls — staging schema assertions
-- Run only against the disposable/local or staging database AFTER applying
-- financial-controls-phase-1.sql. This file performs read-only catalog checks.
begin;

do $$
declare
  v_table text;
  v_fn text;
  v_missing text[] := array[]::text[];
  v_tables text[] := array[
    'financial_control_settings',
    'business_module_permissions',
    'payment_verification_events',
    'sales_partner_commission_setup',
    'commission_collection_allocations',
    'commission_ledger_entries'
  ];
  v_owner_rpcs text[] := array[
    'configure_sales_partner_commission',
    'link_invoice_to_sales_partner_lead',
    'verify_business_payment',
    'reverse_verified_business_payment',
    'allocate_verified_commission_collection',
    'approve_sales_partner_commission',
    'record_sales_partner_commission_payout',
    'record_sales_partner_commission_adjustment',
    'activate_financial_controls',
    'finalize_sales_partner_invoice_set'
  ];
begin
  foreach v_table in array v_tables loop
    if to_regclass('public.' || v_table) is null then
      v_missing := array_append(v_missing, 'missing table public.' || v_table);
    elsif not exists (
      select 1 from pg_class c
      where c.oid = to_regclass('public.' || v_table)
        and c.relrowsecurity
    ) then
      v_missing := array_append(v_missing, 'RLS disabled on public.' || v_table);
    end if;
  end loop;

  if to_regclass('public.commission_ledger_entries') is not null then
    if not exists (
      select 1 from pg_policies
      where schemaname='public'
        and tablename='commission_ledger_entries'
        and policyname='commission_ledger_read'
        and cmd='SELECT'
    ) then
      v_missing := array_append(v_missing, 'Owner/business ledger SELECT policy missing');
    end if;
    if not exists (
      select 1 from pg_policies
      where schemaname='public'
        and tablename='commission_ledger_entries'
        and policyname='commission_ledger_read_salesperson_self'
        and cmd='SELECT'
        and coalesce(qual,'') ilike '%salesperson_id%auth.uid%'
    ) then
      v_missing := array_append(v_missing, 'salesperson self-only ledger SELECT policy missing');
    end if;
  end if;

  if to_regclass('public.payment_verification_events') is not null
     and not exists (
       select 1 from pg_trigger
       where tgrelid='public.payment_verification_events'::regclass
         and tgname='payment_verification_events_append_only'
         and not tgisinternal and tgenabled <> 'D'
     ) then
    v_missing := array_append(v_missing, 'payment verification append-only trigger missing/disabled');
  end if;

  if to_regclass('public.commission_collection_allocations') is not null
     and not exists (
       select 1 from pg_trigger
       where tgrelid='public.commission_collection_allocations'::regclass
         and tgname='commission_allocations_append_only'
         and not tgisinternal and tgenabled <> 'D'
     ) then
    v_missing := array_append(v_missing, 'commission allocation append-only trigger missing/disabled');
  end if;

  if to_regclass('public.commission_ledger_entries') is not null
     and not exists (
       select 1 from pg_trigger
       where tgrelid='public.commission_ledger_entries'::regclass
         and tgname='commission_ledger_append_only'
         and not tgisinternal and tgenabled <> 'D'
     ) then
    v_missing := array_append(v_missing, 'commission ledger append-only trigger missing/disabled');
  end if;

  if to_regclass('public.invoices') is not null
     and not exists (
       select 1 from pg_trigger
       where tgrelid='public.invoices'::regclass
         and tgname='invoices_guard_paid_totals'
         and not tgisinternal and tgenabled <> 'D'
     ) then
    v_missing := array_append(v_missing, 'invoice paid-total guard trigger missing/disabled');
  end if;

  foreach v_fn in array v_owner_rpcs loop
    if not exists (
      select 1 from pg_proc p
      join pg_namespace n on n.oid=p.pronamespace
      where n.nspname='public' and p.proname=v_fn
        and p.prosecdef
    ) then
      v_missing := array_append(v_missing, 'missing SECURITY DEFINER Owner RPC public.' || v_fn);
    end if;
  end loop;

  if cardinality(v_missing) > 0 then
    raise exception E'Financial controls schema assertions failed:\n%',
      array_to_string(v_missing, E'\n');
  end if;
end $$;

rollback;
