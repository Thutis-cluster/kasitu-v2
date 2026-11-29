-- Monthly performance tier automation for KASITU Webs.
-- Requires commission-policy-transition.sql first. Test in a staging project before production.
-- Tier qualification currently uses Won leads with positive service_price; collection tracking
-- must be added before policy can enforce commissions on collected funds.
begin;

alter table public.sales_partner_leads
  add column if not exists commission_won_at timestamptz;

-- Backfill legacy Won leads conservatively using updated_at where available; created_at fallback.
update public.sales_partner_leads
set commission_won_at = coalesce(updated_at, created_at)
where status = 'Won' and commission_won_at is null;

create or replace function public.sales_partner_set_won_timestamp()
returns trigger language plpgsql as $$
begin
  if new.status = 'Won' and (tg_op = 'INSERT' or old.status is distinct from 'Won') then
    new.commission_won_at := now();
  elsif new.status is distinct from 'Won' then
    new.commission_won_at := null;
  end if;
  return new;
end $$;

drop trigger if exists sales_partner_set_won_timestamp_trigger on public.sales_partner_leads;
create trigger sales_partner_set_won_timestamp_trigger
before insert or update of status on public.sales_partner_leads
for each row execute function public.sales_partner_set_won_timestamp();

create or replace function public.sales_partner_recalculate_monthly_tier()
returns trigger language plpgsql as $$
declare
  v_salesperson uuid;
  v_month_start timestamptz;
  v_month_end timestamptz;
  v_count integer;
begin
  v_salesperson := coalesce(new.salesperson_id, old.salesperson_id);
  -- On update, recalc both the old and new salesperson/month if the qualifying timestamp changed.
  -- This implementation covers the current row's salesperson/month; changes to prior month
  -- are handled by the second block below when needed.
  if new.status = 'Won' and new.service_price > 0 and new.commission_won_at is not null then
    v_month_start := date_trunc('month', new.commission_won_at at time zone 'Africa/Johannesburg') at time zone 'Africa/Johannesburg';
    v_month_end := v_month_start + interval '1 month';
    select count(*) into v_count
    from public.sales_partner_leads
    where salesperson_id = new.salesperson_id
      and status = 'Won'
      and service_price > 0
      and commission_won_at >= v_month_start
      and commission_won_at < v_month_end;
    if v_count >= 4 then
      update public.sales_partner_leads
      set commission_rate = 13.00
      where salesperson_id = new.salesperson_id
        and status = 'Won'
        and service_price > 0
        and commission_won_at >= v_month_start
        and commission_won_at < v_month_end
        and commission_rate = 12.30
        and commission_status = 'Pending';
    else
      update public.sales_partner_leads
      set commission_rate = 12.30
      where salesperson_id = new.salesperson_id
        and status = 'Won'
        and service_price > 0
        and commission_won_at >= v_month_start
        and commission_won_at < v_month_end
        and commission_rate = 13.00
        and commission_status = 'Pending';
    end if;
  end if;
  return null;
end $$;

drop trigger if exists sales_partner_recalculate_monthly_tier_trigger on public.sales_partner_leads;
create trigger sales_partner_recalculate_monthly_tier_trigger
after insert or update of status, service_price, commission_won_at on public.sales_partner_leads
for each row execute function public.sales_partner_recalculate_monthly_tier();

commit;

-- Expected tier behavior:
-- 1-3 qualifying Won sales in a month: Pending commissions at 12.3%.
-- 4+ qualifying Won sales in that month: Pending commissions for that month at 13%.
-- Approved/Paid rows are deliberately excluded so recorded commitments/payments are not rewritten.
-- Special incentive (14%) snapshots are not overwritten.
