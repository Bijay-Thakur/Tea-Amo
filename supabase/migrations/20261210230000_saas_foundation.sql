-- Tenant foundation for new cafes. Legacy Tea Amo tables remain isolated from this model.
-- Do not expose the legacy endpoints to newly created organizations.
create extension if not exists pgcrypto;

create table public.organizations (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique check (slug ~ '^[a-z][a-z0-9-]{2,47}$'),
  name text not null check (length(trim(name)) between 2 and 120),
  status text not null default 'trial' check (status in ('trial', 'active', 'past_due', 'canceled')),
  created_at timestamptz not null default now()
);

create table public.locations (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null unique references public.organizations(id) on delete cascade,
  name text not null,
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  locale text not null default 'en',
  timezone text not null default 'UTC',
  business_day_cutoff time not null default time '04:00',
  tax_settings jsonb not null default '{"mode":"exclusive","rates":[]}'::jsonb,
  receipt_settings jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  unique (organization_id, id)
);

create table public.memberships (
  organization_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('owner', 'manager', 'cashier', 'server', 'kitchen')),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  primary key (organization_id, user_id)
);
create unique index one_active_cafe_per_user on public.memberships(user_id) where active;

create table public.catalog_items (
  organization_id uuid not null,
  location_id uuid not null,
  id uuid not null default gen_random_uuid(),
  name text not null,
  category text not null default 'Menu',
  price_minor bigint not null check (price_minor >= 0),
  tax_code text,
  available boolean not null default true,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  primary key (organization_id, location_id, id),
  foreign key (organization_id, location_id) references public.locations(organization_id, id) on delete cascade
);

create table public.dining_tables (
  organization_id uuid not null,
  location_id uuid not null,
  id uuid not null default gen_random_uuid(),
  label text not null,
  seats integer not null default 2 check (seats > 0),
  active boolean not null default true,
  primary key (organization_id, location_id, id),
  unique (location_id, label),
  foreign key (organization_id, location_id) references public.locations(organization_id, id) on delete cascade
);

create table public.pos_orders (
  organization_id uuid not null,
  location_id uuid not null,
  id uuid not null default gen_random_uuid(),
  table_id uuid,
  channel text not null check (channel in ('dine_in', 'takeaway', 'pickup')),
  status text not null default 'open' check (status in ('open', 'sent', 'ready', 'served', 'paid', 'void')),
  version integer not null default 1,
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  subtotal_minor bigint not null default 0,
  discount_minor bigint not null default 0,
  tax_minor bigint not null default 0,
  service_minor bigint not null default 0,
  tip_minor bigint not null default 0,
  total_minor bigint not null default 0,
  opened_by uuid references auth.users(id),
  opened_at timestamptz not null default now(),
  closed_at timestamptz,
  primary key (organization_id, location_id, id),
  foreign key (organization_id, location_id) references public.locations(organization_id, id),
  foreign key (organization_id, location_id, table_id) references public.dining_tables(organization_id, location_id, id)
);
create index pos_orders_location_status_idx on public.pos_orders(organization_id, location_id, status, opened_at desc);

create table public.pos_order_lines (
  organization_id uuid not null,
  location_id uuid not null,
  order_id uuid not null,
  id uuid not null default gen_random_uuid(),
  catalog_item_id uuid,
  name_snapshot text not null,
  quantity integer not null check (quantity > 0),
  unit_price_minor bigint not null check (unit_price_minor >= 0),
  tax_minor bigint not null default 0,
  modifiers_snapshot jsonb not null default '[]'::jsonb,
  preparation_status text not null default 'new' check (preparation_status in ('new', 'sent', 'preparing', 'ready', 'served', 'void')),
  primary key (organization_id, location_id, order_id, id),
  foreign key (organization_id, location_id, order_id) references public.pos_orders(organization_id, location_id, id) on delete cascade,
  foreign key (organization_id, location_id, catalog_item_id) references public.catalog_items(organization_id, location_id, id)
);

create table public.sale_tenders (
  organization_id uuid not null,
  location_id uuid not null,
  order_id uuid not null,
  id uuid not null default gen_random_uuid(),
  method text not null,
  amount_minor bigint not null check (amount_minor > 0),
  currency_code text not null check (currency_code ~ '^[A-Z]{3}$'),
  external_reference text,
  idempotency_key text not null,
  received_at timestamptz not null default now(),
  primary key (organization_id, location_id, id),
  unique (organization_id, idempotency_key),
  foreign key (organization_id, location_id, order_id) references public.pos_orders(organization_id, location_id, id)
);

create table public.inventory_items (
  organization_id uuid not null,
  location_id uuid not null,
  id uuid not null default gen_random_uuid(),
  name text not null,
  unit text not null,
  quantity numeric(16,4) not null default 0,
  reorder_point numeric(16,4) not null default 0,
  active boolean not null default true,
  primary key (organization_id, location_id, id),
  foreign key (organization_id, location_id) references public.locations(organization_id, id)
);

create table public.inventory_movements_v2 (
  organization_id uuid not null,
  location_id uuid not null,
  id uuid not null default gen_random_uuid(),
  item_id uuid not null,
  quantity_delta numeric(16,4) not null check (quantity_delta <> 0),
  reason text not null check (reason in ('purchase', 'sale', 'waste', 'count', 'return', 'transfer')),
  reference_id uuid,
  actor_id uuid references auth.users(id),
  created_at timestamptz not null default now(),
  primary key (organization_id, location_id, id),
  foreign key (organization_id, location_id, item_id) references public.inventory_items(organization_id, location_id, id)
);

create table public.cafe_audit_events (
  organization_id uuid not null,
  location_id uuid not null,
  id bigint generated always as identity,
  actor_id uuid references auth.users(id),
  action text not null,
  entity text not null,
  entity_id text,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  primary key (organization_id, location_id, id),
  foreign key (organization_id, location_id) references public.locations(organization_id, id)
);

create or replace function public.is_cafe_member(p_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.memberships m
    where m.organization_id = p_organization_id and m.user_id = auth.uid() and m.active
  );
$$;

create or replace function public.has_cafe_role(p_organization_id uuid, p_roles text[])
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.memberships m
    where m.organization_id = p_organization_id and m.user_id = auth.uid()
      and m.active and m.role = any(p_roles)
  );
$$;

create or replace function public.create_cafe(
  p_slug text, p_name text, p_currency_code text, p_locale text, p_timezone text
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_org uuid;
  v_timezone text;
begin
  if auth.uid() is null then raise exception 'authentication_required' using errcode = '28000'; end if;
  if not exists (select 1 from auth.users where id = auth.uid() and email_confirmed_at is not null) then
    raise exception 'email_verification_required' using errcode = '28000';
  end if;
  if exists (select 1 from public.memberships where user_id = auth.uid() and active) then
    raise exception 'already_member' using errcode = '23505';
  end if;
  if p_slug !~ '^[a-z][a-z0-9-]{2,47}$' or length(trim(p_name)) not between 2 and 120
     or p_currency_code !~ '^[A-Z]{3}$' then
    raise exception 'invalid_cafe_details' using errcode = '22023';
  end if;
  select name into v_timezone from pg_catalog.pg_timezone_names where name = p_timezone limit 1;
  if v_timezone is null then raise exception 'invalid_timezone' using errcode = '22023'; end if;
  insert into public.organizations(slug, name) values (p_slug, trim(p_name)) returning id into v_org;
  insert into public.locations(organization_id, name, currency_code, locale, timezone)
  values (v_org, trim(p_name), p_currency_code, coalesce(nullif(trim(p_locale), ''), 'en'), p_timezone);
  insert into public.memberships(organization_id, user_id, role) values (v_org, auth.uid(), 'owner');
  return v_org;
end;
$$;

revoke all on function public.create_cafe(text,text,text,text,text) from public, anon;
grant execute on function public.create_cafe(text,text,text,text,text) to authenticated;
revoke all on function public.is_cafe_member(uuid), public.has_cafe_role(uuid,text[]) from public, anon;
grant execute on function public.is_cafe_member(uuid), public.has_cafe_role(uuid,text[]) to authenticated;

alter table public.organizations enable row level security;
alter table public.locations enable row level security;
alter table public.memberships enable row level security;
alter table public.catalog_items enable row level security;
alter table public.dining_tables enable row level security;
alter table public.pos_orders enable row level security;
alter table public.pos_order_lines enable row level security;
alter table public.sale_tenders enable row level security;
alter table public.inventory_items enable row level security;
alter table public.inventory_movements_v2 enable row level security;
alter table public.cafe_audit_events enable row level security;

create policy organizations_member_read on public.organizations for select to authenticated
  using (public.is_cafe_member(id));
create policy locations_member_read on public.locations for select to authenticated
  using (public.is_cafe_member(organization_id));
create policy locations_owner_update on public.locations for update to authenticated
  using (public.has_cafe_role(organization_id, array['owner']))
  with check (public.has_cafe_role(organization_id, array['owner']));
create policy memberships_member_read on public.memberships for select to authenticated
  using (public.is_cafe_member(organization_id));
create policy catalog_member_read on public.catalog_items for select to authenticated
  using (public.is_cafe_member(organization_id));
create policy catalog_manager_insert on public.catalog_items for insert to authenticated
  with check (public.has_cafe_role(organization_id, array['owner','manager']));
create policy catalog_manager_update on public.catalog_items for update to authenticated
  using (public.has_cafe_role(organization_id, array['owner','manager']))
  with check (public.has_cafe_role(organization_id, array['owner','manager']));
create policy tables_member_read on public.dining_tables for select to authenticated
  using (public.is_cafe_member(organization_id));
create policy tables_manager_insert on public.dining_tables for insert to authenticated
  with check (public.has_cafe_role(organization_id, array['owner','manager']));
create policy tables_manager_update on public.dining_tables for update to authenticated
  using (public.has_cafe_role(organization_id, array['owner','manager']))
  with check (public.has_cafe_role(organization_id, array['owner','manager']));
create policy orders_member_read on public.pos_orders for select to authenticated
  using (public.is_cafe_member(organization_id));
create policy lines_member_read on public.pos_order_lines for select to authenticated
  using (public.is_cafe_member(organization_id));
create policy tenders_manager_read on public.sale_tenders for select to authenticated
  using (public.has_cafe_role(organization_id, array['owner','manager','cashier']));
create policy inventory_member_read on public.inventory_items for select to authenticated
  using (public.is_cafe_member(organization_id));
create policy inventory_manager_insert on public.inventory_items for insert to authenticated
  with check (public.has_cafe_role(organization_id, array['owner','manager']));
create policy movements_manager_read on public.inventory_movements_v2 for select to authenticated
  using (public.has_cafe_role(organization_id, array['owner','manager']));
create policy audit_owner_read on public.cafe_audit_events for select to authenticated
  using (public.has_cafe_role(organization_id, array['owner']));

revoke all on public.organizations, public.locations, public.memberships, public.catalog_items,
  public.dining_tables, public.pos_orders, public.pos_order_lines, public.sale_tenders,
  public.inventory_items, public.inventory_movements_v2, public.cafe_audit_events from anon, authenticated;
grant select on public.organizations, public.memberships, public.pos_orders, public.pos_order_lines,
  public.sale_tenders, public.inventory_movements_v2, public.cafe_audit_events to authenticated;
grant select, update on public.locations to authenticated;
grant select, insert, update on public.catalog_items, public.dining_tables to authenticated;
grant select, insert on public.inventory_items to authenticated;
