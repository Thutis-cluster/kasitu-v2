-- Monthly performance tier automation for KASITU Webs.
-- Requires commission-policy-transition.sql first. Test in a staging project before production.
-- Tier qualification currently uses Won leads with positive service_price; collection tracking
-- must be added before policy can enforce commissions on collected funds.
begin;

alter table public.sales_partner_leads
  add column if not exists commission_won_at timestamptz;

-- Legacy Won leads: approximate their won month from existing update/creation timestamps.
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

-- Recalculate a single salesperson/calendar-month tier. Pending standard-tier rows only
-- change between 12.3% and 13%. Approved/Paid and special 14% records are not rewritten.
create or replace function public.sales_partner_recalculate_monthly_tier_for(
  p_salesperson uuid,
  p_month_start timestamptz
)
returns void language plpgsql as $$
declare
  v_month_end timestamptz := p_month_start + interval '1 month';
  v_count integer;
begin
  select count(*) into v_count
  from public.sales_partner_leads
  where salesperson_id = p_salesperson
    and status = 'Won'
    and service_price > 0
    and commission_won_at >= p_month_start
    and commission_won_at < v_month_end;

  if v_count >= 4 then
    update public.sales_partner_leads
    set commission_rate = 13.00
    where salesperson_id = p_salesperson
      and status = 'Won'
      and service_price > 0
      and commission_won_at >= p_month_start
      and commission_won_at < v_month_end
      and commission_rate = 12.30
      and commission_status = 'Pending';
  else
    update public.sales_partner_leads
    set commission_rate = 12.30
    where salesperson_id = p_salesperson
      and status = 'Won'
      and service_price > 0
      and commission_won_at >= p_month_start
      and commission_won_at < v_month_end
      and commission_rate = 13.00
      and commission_status = 'Pending';
  end if;
end $$;

create or replace function public.sales_partner_recalculate_monthly_tier_trigger_fn()
returns trigger language plpgsql as $$
declare
  v_old_month timestamptz;
  v_new_month timestamptz;
begin
  if tg_op = 'UPDATE' and old.status = 'Won' and old.commission_won_at is not null then
    v_old_month := date_trunc('month', old.commission_won_at at time zone 'Africa/Johannesburg') at time zone 'Africa/Johannesburg';
    perform public.sales_partner_recalculate_monthly_tier_for(old.salesperson_id, v_old_month);
  end if;

  if new.status = 'Won' and new.service_price > 0 and new.commission_won_at is not null then
    v_new_month := date_trunc('month', new.commission_won_at at time zone 'Africa/Johannesburg') at time zone 'Africa/Johannesburg';
    -- Avoid duplicate recalculation when the old and new month/salesperson are identical.
    if tg_op <> 'UPDATE' or old.status is distinct from 'Won'
      or old.salesperson_id is distinct from new.salesperson_id
      or old.commission_won_at is distinct from new.commission_won_at then
      perform public.sales_partner_recalculate_monthly_tier_for(new.salesperson_id, v_new_month);
    end if;
  end if;
  return null;
end $$;

drop trigger if exists sales_partner_recalculate_monthly_tier_trigger on public.sales_partner_leads;
create trigger sales_partner_recalculate_monthly_tier_trigger
after insert or update of status, service_price, commission_won_at, salesperson_id on public.sales_partner_leads
for each row execute function public.sales_partner_recalculate_monthly_tier_trigger_fn();

commit;

-- Expected tier behavior:
-- 1-3 qualifying Won sales in a month: Pending standard commissions at 12.3%.
-- 4+ qualifying Won sales in a month: Pending commissions for that month at 13%.
-- If a Won sale is later reversed or moved to another month, affected Pending rows recalculate.
-- Approved/Paid rows are deliberately excluded so recorded commitments/payments are not rewritten.
-- Special incentive (14%) snapshots are not overwritten.
