-- KASITU Webs commission-policy transition (effective 2026-12-01)
-- Apply only after review/testing in the Supabase project. Does not rewrite historical lead rates/amounts.
-- Existing 14.00 rates remain valid to preserve previously recorded commission history.

alter table public.sales_partners
  alter column commission_rate set default 12.30;

-- Update active partner profiles to the new standard rate; lead snapshots remain historical.
update public.sales_partners set commission_rate = 12.30 where commission_rate = 14.00;

alter table public.sales_partner_leads
  alter column commission_rate set default 12.30;

alter table public.sales_partners
  drop constraint if exists sales_partners_commission_rate_check;
alter table public.sales_partners
  add constraint sales_partners_commission_rate_check
  check (commission_rate in (12.30, 13.00, 14.00));

alter table public.sales_partner_leads
  drop constraint if exists sales_partner_leads_commission_rate_check;
alter table public.sales_partner_leads
  add constraint sales_partner_leads_commission_rate_check
  check (commission_rate in (12.30, 13.00, 14.00));

comment on column public.sales_partners.commission_rate is
  'Current standard partner rate: 12.3%. 13% monthly performance tier and 14% approved special incentives apply to qualifying lead snapshots.';

comment on column public.sales_partner_leads.commission_rate is
  'Rate snapshot for this lead: 12.3% standard, 13% monthly performance tier, or 14% approved special incentive. Existing snapshots are preserved.';
