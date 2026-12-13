-- KASITU Webs Commission Phase 1C
-- LOCAL TEST FIXTURES ONLY
-- Uses only synthetic @test.kasitu.local Auth users.
-- Do NOT run against production.

begin;

-- Safety preflight: this fixture must only run in an isolated test database.
do $table_preflight$
begin
  if to_regclass('public.business_members') is not null
     or to_regclass('public.clients') is not null
     or to_regclass('public.sales_partner_leads') is not null then
    raise exception
      'Fixture aborted: one or more target tables already exist. Use a clean, isolated local test database.';
  end if;
end;
$table_preflight$;

-- Preflight: require all seven synthetic test users.
do $preflight$
declare
  v_user_count integer;
begin
  select count(*) into v_user_count
  from auth.users
  where email in (
    'owner-a@test.kasitu.local',
    'owner-b@test.kasitu.local',
    'manager-a@test.kasitu.local',
    'sales-a@test.kasitu.local',
    'sales-b@test.kasitu.local',
    'staff-a@test.kasitu.local',
    'viewer-a@test.kasitu.local'
  );

  if v_user_count <> 7 then
    raise exception 'Fixture aborted: expected 7 synthetic Auth users, found %.',
      v_user_count;
  end if;
end;
$preflight$;


-- Minimal local membership model for Phase 1C authorization tests.
create table public.business_members (
  user_id uuid primary key references auth.users(id) on delete cascade,
  business_owner_id uuid not null references auth.users(id) on delete restrict,
  role text not null check (role in ('owner','manager','staff','viewer')),
  status text not null default 'active'
    check (status in ('active','inactive','suspended'))
);

-- Owner A owns Business A.
insert into public.business_members (user_id, business_owner_id, role)
select id, id, 'owner'
from auth.users
where email = 'owner-a@test.kasitu.local';

-- Owner B owns Business B.
insert into public.business_members (user_id, business_owner_id, role)
select id, id, 'owner'
from auth.users
where email = 'owner-b@test.kasitu.local';

-- Team members belong only to Business A.
insert into public.business_members (user_id, business_owner_id, role)
select u.id, o.id, 'manager'
from auth.users u
cross join auth.users o
where u.email = 'manager-a@test.kasitu.local'
  and o.email = 'owner-a@test.kasitu.local';

insert into public.business_members (user_id, business_owner_id, role)
select u.id, o.id, 'staff'
from auth.users u
cross join auth.users o
where u.email = 'staff-a@test.kasitu.local'
  and o.email = 'owner-a@test.kasitu.local';

insert into public.business_members (user_id, business_owner_id, role)
select u.id, o.id, 'viewer'
from auth.users u
cross join auth.users o
where u.email = 'viewer-a@test.kasitu.local'
  and o.email = 'owner-a@test.kasitu.local';

-- Salespeople are deliberately not business_members.
-- They are represented as salesperson_id on partner leads.

-- Authorization helpers used by the Phase 1C draft.
create or replace function public.current_business_owner_id()
returns uuid
language sql
stable
security definer
set search_path = pg_catalog
as $$
  select bm.business_owner_id
  from public.business_members bm
  where bm.user_id = auth.uid()
    and bm.status = 'active'
  limit 1
$$;

create or replace function public.current_business_role()
returns text
language sql
stable
security definer
set search_path = pg_catalog
as $$
  select bm.role
  from public.business_members bm
  where bm.user_id = auth.uid()
    and bm.status = 'active'
  limit 1
$$;

-- Minimal clients required for the Phase 1C client-link RPCs.
create table public.clients (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete restrict,
  client_code text not null,
  business_name text not null,
  unique (owner_id, client_code)
);

-- Minimal partner-lead table needed for Phase 1C.
create table public.sales_partner_leads (
  id uuid primary key default gen_random_uuid(),
  manager_id uuid not null references auth.users(id) on delete restrict,
  salesperson_id uuid not null references auth.users(id) on delete restrict,
  business_name text not null,
  status text not null,
  service_price numeric(12,2) not null default 0
);

-- Business A synthetic clients.
insert into public.clients (owner_id, client_code, business_name)
select owner_a.id, 'CLIENT-A1', 'Synthetic Client A1'
from auth.users owner_a
where owner_a.email = 'owner-a@test.kasitu.local';

insert into public.clients (owner_id, client_code, business_name)
select owner_a.id, 'CLIENT-A2', 'Synthetic Client A2'
from auth.users owner_a
where owner_a.email = 'owner-a@test.kasitu.local';

-- Business B synthetic client.
insert into public.clients (owner_id, client_code, business_name)
select owner_b.id, 'CLIENT-B1', 'Synthetic Client B1'
from auth.users owner_b
where owner_b.email = 'owner-b@test.kasitu.local';

-- Won partner lead for Sales A / Business A.
insert into public.sales_partner_leads
  (manager_id, salesperson_id, business_name, status, service_price)
select owner_a.id, sales_a.id, 'Synthetic Partner Lead A1', 'Won', 5000.00
from auth.users owner_a
cross join auth.users sales_a
where owner_a.email = 'owner-a@test.kasitu.local'
  and sales_a.email = 'sales-a@test.kasitu.local';

-- Non-Won partner lead for Business A (T18).
insert into public.sales_partner_leads
  (manager_id, salesperson_id, business_name, status, service_price)
select owner_a.id, sales_a.id, 'Synthetic Partner Lead A2 - Not Won', 'Contacted', 2500.00
from auth.users owner_a
cross join auth.users sales_a
where owner_a.email = 'owner-a@test.kasitu.local'
  and sales_a.email = 'sales-a@test.kasitu.local';

-- Won partner lead for Sales B / Business B.
insert into public.sales_partner_leads
  (manager_id, salesperson_id, business_name, status, service_price)
select owner_b.id, sales_b.id, 'Synthetic Partner Lead B1', 'Won', 7000.00
from auth.users owner_b
cross join auth.users sales_b
where owner_b.email = 'owner-b@test.kasitu.local'
  and sales_b.email = 'sales-b@test.kasitu.local';

-- Postflight: verify expected fixture counts before committing.
do $postflight$
declare
  v_members integer;
  v_clients integer;
  v_leads integer;
  v_sales_members integer;
  v_role_mismatches integer;
begin
  select count(*) into v_members from public.business_members;
  select count(*) into v_clients from public.clients;
  select count(*) into v_leads from public.sales_partner_leads;

  select count(*) into v_sales_members
  from public.business_members bm
  join auth.users u on u.id = bm.user_id
  where u.email in (
    'sales-a@test.kasitu.local',
    'sales-b@test.kasitu.local'
  );

  -- Verify every expected role and business-owner mapping exactly.
  select count(*) into v_role_mismatches
  from (
    values
      ('owner-a@test.kasitu.local', 'owner-a@test.kasitu.local', 'owner'),
      ('owner-b@test.kasitu.local', 'owner-b@test.kasitu.local', 'owner'),
      ('manager-a@test.kasitu.local', 'owner-a@test.kasitu.local', 'manager'),
      ('staff-a@test.kasitu.local', 'owner-a@test.kasitu.local', 'staff'),
      ('viewer-a@test.kasitu.local', 'owner-a@test.kasitu.local', 'viewer')
  ) expected(user_email, owner_email, expected_role)
  left join auth.users u on u.email = expected.user_email
  left join auth.users o on o.email = expected.owner_email
  left join public.business_members bm on bm.user_id = u.id
  where u.id is null
     or o.id is null
     or bm.user_id is null
     or bm.business_owner_id <> o.id
     or bm.role <> expected.expected_role
     or bm.status <> 'active';

  if v_members <> 5 or v_clients <> 3 or v_leads <> 3
     or v_sales_members <> 0 or v_role_mismatches <> 0 then
    raise exception
      'Fixture verification failed: memberships %, clients %, partner leads %, salesperson memberships %, role mismatches %.',
      v_members, v_clients, v_leads, v_sales_members, v_role_mismatches;
  end if;

  raise notice 'Fixture verified: 5 memberships, 3 clients, 3 partner leads, 0 salesperson memberships.';
end;
$postflight$;

commit;
