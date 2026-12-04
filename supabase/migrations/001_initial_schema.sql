-- SMART BIZ IQ — initial multi-tenant database foundation
-- Apply this migration in the Supabase SQL Editor for the project.
-- All money values are stored as NUMERIC, never floating point.

create extension if not exists pgcrypto;

create schema if not exists private;
revoke all on schema private from PUBLIC, anon;
grant usage on schema private to authenticated;

create table if not exists public.shops (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 2 and 120),
  business_type text not null default 'general',
  currency_code text not null default 'IQD' check (currency_code ~ '^[A-Z]{3}$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.shop_members (
  shop_id uuid not null references public.shops(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null default 'owner' check (role in ('owner','manager','cashier')),
  created_at timestamptz not null default now(),
  primary key (shop_id, user_id)
);

-- Security-definer helpers avoid recursive RLS checks on shop_members.
create or replace function private.is_shop_member(target_shop uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $fn$
  select (select auth.uid()) is not null and exists (
    select 1 from public.shop_members m
    where m.shop_id = target_shop and m.user_id = (select auth.uid())
  );
$fn$;

create or replace function private.has_shop_role(target_shop uuid, allowed_roles text[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $fn$
  select (select auth.uid()) is not null and exists (
    select 1 from public.shop_members m
    where m.shop_id = target_shop
      and m.user_id = (select auth.uid())
      and m.role = any(allowed_roles)
  );
$fn$;

-- Create a shop and make the authenticated caller its owner in one operation.
create or replace function private.create_shop(shop_name text, shop_type text default 'general')
returns uuid
language plpgsql
security definer
set search_path = ''
as $fn$
declare
  new_shop_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;
  if shop_name is null or length(trim(shop_name)) < 2 or length(trim(shop_name)) > 120 then
    raise exception 'Shop name must be between 2 and 120 characters';
  end if;

  insert into public.shops(name, business_type)
  values (trim(shop_name), coalesce(nullif(trim(shop_type), ''), 'general'))
  returning id into new_shop_id;

  insert into public.shop_members(shop_id, user_id, role)
  values (new_shop_id, auth.uid(), 'owner');

  return new_shop_id;
end;
$fn$;

-- Public RPC entry point; privileged implementation remains private.
create or replace function public.create_shop(shop_name text, shop_type text default 'general')
returns uuid
language plpgsql
security invoker
set search_path = ''
as $rpc$
begin
  if (select auth.uid()) is null then raise exception 'Authentication required'; end if;
  return private.create_shop(shop_name, shop_type);
end;
$rpc$;

create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  shop_id uuid not null references public.shops(id) on delete cascade,
  name text not null check (length(trim(name)) between 1 and 180),
  sku text,
  barcode text,
  purchase_price numeric(18,2) not null default 0 check (purchase_price >= 0),
  sale_price numeric(18,2) not null default 0 check (sale_price >= 0),
  quantity numeric(18,3) not null default 0 check (quantity >= 0),
  low_stock_threshold numeric(18,3) not null default 0 check (low_stock_threshold >= 0),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (shop_id, sku),
  unique (shop_id, barcode),
  unique (id, shop_id)
);

create table if not exists public.customers (
  id uuid primary key default gen_random_uuid(),
  shop_id uuid not null references public.shops(id) on delete cascade,
  name text not null check (length(trim(name)) between 1 and 180),
  phone text,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, shop_id)
);

create table if not exists public.sales (
  id uuid primary key default gen_random_uuid(),
  shop_id uuid not null references public.shops(id) on delete cascade,
  customer_id uuid,
  invoice_number text not null,
  status text not null default 'completed' check (status in ('draft','completed','void')),
  subtotal numeric(18,2) not null default 0 check (subtotal >= 0),
  discount numeric(18,2) not null default 0 check (discount >= 0),
  total numeric(18,2) not null default 0 check (total >= 0),
  paid_amount numeric(18,2) not null default 0 check (paid_amount >= 0),
  notes text,
  sold_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  unique (shop_id, invoice_number),
  unique (id, shop_id),
  constraint sales_customer_same_shop foreign key (customer_id, shop_id)
    references public.customers(id, shop_id) deferrable initially immediate
);

-- Composite key needed to guarantee a sale cannot reference another shop's customer.
create table if not exists public.sale_items (
  id uuid primary key default gen_random_uuid(),
  shop_id uuid not null references public.shops(id) on delete cascade,
  sale_id uuid not null,
  product_id uuid,
  product_name text not null,
  quantity numeric(18,3) not null check (quantity > 0),
  unit_price numeric(18,2) not null check (unit_price >= 0),
  unit_cost numeric(18,2) not null default 0 check (unit_cost >= 0),
  line_total numeric(18,2) not null check (line_total >= 0),
  constraint sale_items_sale_same_shop foreign key (sale_id, shop_id)
    references public.sales(id, shop_id) on delete cascade,
  constraint sale_items_product_same_shop foreign key (product_id, shop_id)
    references public.products(id, shop_id) on delete set null (product_id)
);

create table if not exists public.expenses (
  id uuid primary key default gen_random_uuid(),
  shop_id uuid not null references public.shops(id) on delete cascade,
  title text not null check (length(trim(title)) between 1 and 180),
  category text not null default 'other',
  amount numeric(18,2) not null check (amount > 0),
  notes text,
  spent_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(),
  shop_id uuid not null references public.shops(id) on delete cascade,
  sale_id uuid not null,
  amount numeric(18,2) not null check (amount > 0),
  method text not null default 'cash' check (method in ('cash','card','transfer','other')),
  paid_at timestamptz not null default now(),
  notes text,
  constraint payments_sale_same_shop foreign key (sale_id, shop_id)
    references public.sales(id, shop_id) on delete cascade
);

create table if not exists public.inventory_movements (
  id uuid primary key default gen_random_uuid(),
  shop_id uuid not null references public.shops(id) on delete cascade,
  product_id uuid not null,
  movement_type text not null check (movement_type in ('opening','purchase','sale','return','adjustment')),
  quantity_change numeric(18,3) not null check (quantity_change <> 0),
  reference_id uuid,
  notes text,
  created_at timestamptz not null default now(),
  constraint inventory_product_same_shop foreign key (product_id, shop_id)
    references public.products(id, shop_id) on delete cascade
);

-- Composite unique keys used by tenant-safe foreign keys.

create index if not exists shop_members_user_idx on public.shop_members(user_id);
create index if not exists products_shop_name_idx on public.products(shop_id, name);
create index if not exists customers_shop_name_idx on public.customers(shop_id, name);
create index if not exists sales_shop_sold_at_idx on public.sales(shop_id, sold_at desc);
create index if not exists expenses_shop_spent_at_idx on public.expenses(shop_id, spent_at desc);
create index if not exists payments_shop_paid_at_idx on public.payments(shop_id, paid_at desc);
create index if not exists inventory_shop_product_idx on public.inventory_movements(shop_id, product_id, created_at desc);

-- Enable Row Level Security on every tenant-owned table.
alter table public.shops enable row level security;
alter table public.shop_members enable row level security;
alter table public.products enable row level security;
alter table public.customers enable row level security;
alter table public.sales enable row level security;
alter table public.sale_items enable row level security;
alter table public.expenses enable row level security;
alter table public.payments enable row level security;
alter table public.inventory_movements enable row level security;

create policy "members can view their shops" on public.shops
for select to authenticated using (private.is_shop_member(id));

create policy "owners and managers can update shop profile" on public.shops
for update to authenticated using (private.has_shop_role(id, array['owner','manager']))
with check (private.has_shop_role(id, array['owner','manager']));

create policy "members can view shop memberships" on public.shop_members
for select to authenticated using (private.is_shop_member(shop_id));

create policy "owners can manage memberships" on public.shop_members
for all to authenticated using (private.has_shop_role(shop_id, array['owner']))
with check (private.has_shop_role(shop_id, array['owner']));

create policy "shop members can read products" on public.products
for select to authenticated using (private.is_shop_member(shop_id));
create policy "shop managers can add products" on public.products
for insert to authenticated with check (private.has_shop_role(shop_id, array['owner','manager']));
create policy "shop managers can update products" on public.products
for update to authenticated using (private.has_shop_role(shop_id, array['owner','manager']))
with check (private.has_shop_role(shop_id, array['owner','manager']));
create policy "owners can delete products" on public.products
for delete to authenticated using (private.has_shop_role(shop_id, array['owner']));

create policy "shop members can read customers" on public.customers
for select to authenticated using (private.is_shop_member(shop_id));
create policy "shop staff can add customers" on public.customers
for insert to authenticated with check (private.is_shop_member(shop_id));
create policy "shop staff can update customers" on public.customers
for update to authenticated using (private.is_shop_member(shop_id)) with check (private.is_shop_member(shop_id));
create policy "owners can delete customers" on public.customers
for delete to authenticated using (private.has_shop_role(shop_id, array['owner']));

create policy "shop members can read sales" on public.sales
for select to authenticated using (private.is_shop_member(shop_id));
create policy "shop staff can create sales" on public.sales
for insert to authenticated with check (private.has_shop_role(shop_id, array['owner','manager','cashier']));
create policy "owners and managers can update sales" on public.sales
for update to authenticated using (private.has_shop_role(shop_id, array['owner','manager']))
with check (private.has_shop_role(shop_id, array['owner','manager']));

create policy "shop members can read sale items" on public.sale_items
for select to authenticated using (private.is_shop_member(shop_id));
create policy "shop staff can create sale items" on public.sale_items
for insert to authenticated with check (private.has_shop_role(shop_id, array['owner','manager','cashier']));
create policy "owners and managers can update sale items" on public.sale_items
for update to authenticated using (private.has_shop_role(shop_id, array['owner','manager']))
with check (private.has_shop_role(shop_id, array['owner','manager']));

create policy "shop members can read expenses" on public.expenses
for select to authenticated using (private.is_shop_member(shop_id));
create policy "owners and managers can add expenses" on public.expenses
for insert to authenticated with check (private.has_shop_role(shop_id, array['owner','manager']));
create policy "owners and managers can update expenses" on public.expenses
for update to authenticated using (private.has_shop_role(shop_id, array['owner','manager']))
with check (private.has_shop_role(shop_id, array['owner','manager']));
create policy "owners can delete expenses" on public.expenses
for delete to authenticated using (private.has_shop_role(shop_id, array['owner']));

create policy "shop members can read payments" on public.payments
for select to authenticated using (private.is_shop_member(shop_id));
create policy "shop staff can record payments" on public.payments
for insert to authenticated with check (private.has_shop_role(shop_id, array['owner','manager','cashier']));

create policy "shop members can read inventory movements" on public.inventory_movements
for select to authenticated using (private.is_shop_member(shop_id));
create policy "shop managers can record inventory movements" on public.inventory_movements
for insert to authenticated with check (private.has_shop_role(shop_id, array['owner','manager']));

grant usage on schema public to authenticated;
grant select, update on public.shops to authenticated;
grant select, insert, update, delete on public.shop_members to authenticated;
grant insert, select, update, delete on public.products to authenticated;
grant insert, select, update, delete on public.customers to authenticated;
grant insert, select, update on public.sales to authenticated;
grant insert, select, update on public.sale_items to authenticated;
grant insert, select, update, delete on public.expenses to authenticated;
grant insert, select on public.payments to authenticated;
grant insert, select on public.inventory_movements to authenticated;
revoke all on function private.is_shop_member(uuid) from PUBLIC, anon;
revoke all on function private.has_shop_role(uuid, text[]) from PUBLIC, anon;
revoke all on function private.create_shop(text, text) from PUBLIC, anon;
revoke all on function public.create_shop(text, text) from PUBLIC, anon;
grant execute on function private.is_shop_member(uuid) to authenticated;
grant execute on function private.has_shop_role(uuid, text[]) to authenticated;
grant execute on function private.create_shop(text, text) to authenticated;
grant execute on function public.create_shop(text, text) to authenticated;
