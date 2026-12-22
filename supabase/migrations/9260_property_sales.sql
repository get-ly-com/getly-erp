-- 9260 Property sales: listings, buyers' wish lists and matching, viewings, offers, deals with commission shares.
--
-- Lives in CRM, so sales people need CRM access and never the books. Rent, deposits, unit boards and instalment plans stay in
-- Accounting (migrations 174 and 175); a listing can point at one of those units.
--   * A listing goes to market only when it is ready: a price (or "price on request"), a description, a photo, and an
--     advertising permit that has not run out when the company says permits are needed.
--   * Accepting an offer opens one deal per listing. A deal completes only when its required steps are ticked.
--   * Completing a deal can raise the commission invoice as a DRAFT, so accounts can add tax before sending it.
--   * Agents' commission shares are a record of who is owed what. They do not post to the books.
-- Tables have RLS on with no policies: everything goes through the functions below.
-- Rollback: supabase/rollback/9260_property_sales_down.sql

set local lock_timeout = '5s';

-- Who may do what ---------------------------------------------------------------------------------------------------------
create or replace function crm.require_property_read(p_tenant uuid) returns void
language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid()) then raise exception 'Not found'; end if;
  perform access.check(p_tenant, false, true, 'You can’t open property sales');
end $$;

create or replace function crm.require_property_edit(p_tenant uuid) returns void
language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  select role into v_role from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid();
  if v_role is null then raise exception 'Not found'; end if;
  perform access.check(p_tenant, false, v_role <> 'viewer', 'Your role can only view this company');
end $$;

create or replace function crm.require_property_manage(p_tenant uuid) returns void
language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  select role into v_role from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid();
  if v_role is null then raise exception 'Not found'; end if;
  perform access.check(p_tenant, true, v_role in ('owner', 'admin'), 'Only owners and admins can do that');
end $$;

-- Tables ------------------------------------------------------------------------------------------------------------------
create table if not exists crm.property_sites (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  slug text unique check (slug ~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' and slug <> 'private'),
  enabled boolean not null default false,
  name text check (length(name) <= 120),
  strapline text check (length(strapline) <= 160),
  intro text check (length(intro) <= 2000),
  hero_url text check (hero_url ~ '^https://' and length(hero_url) <= 1000),
  email text check (length(email) <= 254),
  phone text check (length(phone) <= 40),
  whatsapp text check (length(whatsapp) <= 40),
  require_permit boolean not null default false,
  updated_at timestamptz not null default now()
);

create table if not exists crm.property_listings (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  number int not null,
  title text not null check (length(btrim(title)) between 1 and 120),
  kind text not null check (kind in ('sale', 'rent')),
  property_type text not null default 'apartment' check (property_type in ('apartment', 'penthouse', 'villa', 'townhouse', 'house', 'estate', 'land', 'office', 'retail', 'warehouse', 'building', 'hotel', 'other')),
  status text not null default 'draft' check (status in ('draft', 'available', 'under_offer', 'closed', 'withdrawn')),
  is_private boolean not null default false,
  price numeric check (price > 0 and price < 1e13),
  price_on_request boolean not null default false,
  rent_period text check (rent_period in ('month', 'year', 'week', 'night')),
  bedrooms int check (bedrooms between 0 and 99),
  bathrooms numeric check (bathrooms between 0 and 99),
  parking int check (parking between 0 and 999),
  area_sqm numeric check (area_sqm > 0),
  plot_sqm numeric check (plot_sqm > 0),
  year_built int check (year_built between 1000 and 2200),
  floor text check (length(floor) <= 40),
  furnishing text check (furnishing in ('furnished', 'part', 'unfurnished')),
  tenure text check (length(tenure) <= 60),
  service_charge numeric check (service_charge >= 0),
  ready_on date,
  address text check (length(address) <= 300),
  area text check (length(area) <= 100),
  city text check (length(city) <= 100),
  country text check (length(country) <= 60),
  headline text check (length(headline) <= 200),
  description text check (length(description) <= 8000),
  features text[] not null default '{}',
  photos text[] not null default '{}',
  floor_plans text[] not null default '{}',
  film_url text check (film_url ~ '^https://' and length(film_url) <= 1000),
  tour_url text check (tour_url ~ '^https://' and length(tour_url) <= 1000),
  permit_number text check (length(permit_number) <= 80),
  permit_ends date,
  mandate text not null default 'open' check (mandate in ('exclusive', 'open')),
  mandate_ends date,
  commission_percent numeric check (commission_percent between 0 and 100),
  owner_contact_id uuid references crm.contacts(id) on delete set null,
  agent_id uuid references auth.users(id) on delete set null,
  unit_id uuid references accounting.rental_units(id) on delete set null,
  private_note text check (length(private_note) <= 4000),
  listed_on date,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, number)
);
create index if not exists property_listings_status_idx on crm.property_listings (tenant_id, status);
create index if not exists property_listings_owner_idx on crm.property_listings (owner_contact_id);
create index if not exists property_listings_agent_idx on crm.property_listings (agent_id);
create index if not exists property_listings_unit_idx on crm.property_listings (unit_id);

create table if not exists crm.property_price_changes (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  listing_id uuid not null references crm.property_listings(id) on delete cascade,
  old_price numeric, new_price numeric,
  changed_by uuid, changed_at timestamptz not null default now()
);
create index if not exists property_price_changes_idx on crm.property_price_changes (listing_id, changed_at);
create index if not exists property_price_changes_tenant_idx on crm.property_price_changes (tenant_id);

create table if not exists crm.property_views (
  listing_id uuid not null references crm.property_listings(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  day date not null default current_date,
  views int not null default 0,
  primary key (listing_id, day)
);
create index if not exists property_views_tenant_idx on crm.property_views (tenant_id);

create table if not exists crm.property_enquiries (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  listing_id uuid references crm.property_listings(id) on delete set null,
  contact_id uuid references crm.contacts(id) on delete cascade,
  lead_id uuid references crm.leads(id) on delete set null,
  message text check (length(message) <= 2000),
  email text check (length(email) <= 254), phone text check (length(phone) <= 40), -- as typed; the contact itself is not changed by a visitor
  wants_viewing boolean not null default false,
  handled_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists property_enquiries_tenant_idx on crm.property_enquiries (tenant_id, created_at desc);
create index if not exists property_enquiries_listing_idx on crm.property_enquiries (listing_id);
create index if not exists property_enquiries_contact_idx on crm.property_enquiries (contact_id);
create index if not exists property_enquiries_lead_idx on crm.property_enquiries (lead_id);

create table if not exists crm.property_requirements (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  contact_id uuid not null references crm.contacts(id) on delete cascade,
  kind text not null check (kind in ('sale', 'rent')),
  min_price numeric check (min_price >= 0), max_price numeric check (max_price > 0),
  min_bedrooms int check (min_bedrooms between 0 and 99),
  min_area_sqm numeric check (min_area_sqm > 0),
  types text[] not null default '{}', places text[] not null default '{}', must_haves text[] not null default '{}',
  finance text check (finance in ('cash', 'mortgage', 'unknown')),
  timing text check (length(timing) <= 80), note text check (length(note) <= 2000),
  active boolean not null default true,
  agent_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  check (min_price is null or max_price is null or min_price <= max_price)
);
create index if not exists property_requirements_tenant_idx on crm.property_requirements (tenant_id, active);
create index if not exists property_requirements_contact_idx on crm.property_requirements (contact_id);
create index if not exists property_requirements_agent_idx on crm.property_requirements (agent_id);

create table if not exists crm.property_viewings (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  listing_id uuid not null references crm.property_listings(id) on delete cascade,
  contact_id uuid not null references crm.contacts(id) on delete cascade,
  agent_id uuid references auth.users(id) on delete set null,
  starts_at timestamptz not null,
  minutes int not null default 45 check (minutes between 10 and 480),
  status text not null default 'booked' check (status in ('booked', 'done', 'cancelled', 'no_show')),
  note text check (length(note) <= 1000),
  interest int check (interest between 1 and 5),
  feedback text check (length(feedback) <= 2000),
  created_by uuid, created_at timestamptz not null default now()
);
create index if not exists property_viewings_time_idx on crm.property_viewings (tenant_id, starts_at);
create index if not exists property_viewings_listing_idx on crm.property_viewings (listing_id);
create index if not exists property_viewings_contact_idx on crm.property_viewings (contact_id);
create index if not exists property_viewings_agent_idx on crm.property_viewings (agent_id);

create table if not exists crm.property_offers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  listing_id uuid not null references crm.property_listings(id) on delete cascade,
  contact_id uuid not null references crm.contacts(id) on delete restrict,
  amount numeric not null check (amount > 0),
  finance text not null default 'unknown' check (finance in ('cash', 'mortgage', 'unknown')),
  conditions text check (length(conditions) <= 2000),
  good_until date,
  status text not null default 'open' check (status in ('open', 'countered', 'accepted', 'declined', 'withdrawn')),
  history jsonb not null default '[]',
  created_by uuid, created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create index if not exists property_offers_tenant_idx on crm.property_offers (tenant_id, status);
create index if not exists property_offers_listing_idx on crm.property_offers (listing_id);
create index if not exists property_offers_contact_idx on crm.property_offers (contact_id);

create table if not exists crm.property_deals (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  listing_id uuid not null references crm.property_listings(id) on delete restrict,
  offer_id uuid references crm.property_offers(id) on delete set null,
  buyer_contact_id uuid not null references crm.contacts(id) on delete restrict,
  price numeric not null check (price > 0),
  commission numeric not null default 0 check (commission >= 0),
  commission_from text not null default 'owner' check (commission_from in ('owner', 'buyer')),
  status text not null default 'open' check (status in ('open', 'completed', 'cancelled')),
  target_date date, completed_on date,
  cancel_reason text check (length(cancel_reason) <= 500),
  invoice_id uuid references accounting.invoices(id) on delete set null,
  created_by uuid, created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create unique index if not exists property_deals_one_live on crm.property_deals (listing_id) where status = 'open';
create index if not exists property_deals_tenant_idx on crm.property_deals (tenant_id, status);
create index if not exists property_deals_offer_idx on crm.property_deals (offer_id);
create index if not exists property_deals_buyer_idx on crm.property_deals (buyer_contact_id);
create index if not exists property_deals_invoice_idx on crm.property_deals (invoice_id);

create table if not exists crm.property_deal_steps (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  deal_id uuid not null references crm.property_deals(id) on delete cascade,
  position int not null, name text not null check (length(btrim(name)) between 1 and 160),
  required boolean not null default false,
  due_on date, done_at timestamptz, done_by uuid
);
create index if not exists property_deal_steps_idx on crm.property_deal_steps (deal_id, position);
create index if not exists property_deal_steps_tenant_idx on crm.property_deal_steps (tenant_id);

create table if not exists crm.property_deal_shares (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  deal_id uuid not null references crm.property_deals(id) on delete cascade,
  person text not null check (length(btrim(person)) between 1 and 120),
  user_id uuid references auth.users(id) on delete set null,
  percent numeric not null check (percent > 0 and percent <= 100),
  paid_on date
);
create index if not exists property_deal_shares_idx on crm.property_deal_shares (deal_id);
create index if not exists property_deal_shares_tenant_idx on crm.property_deal_shares (tenant_id);
create index if not exists property_deal_shares_user_idx on crm.property_deal_shares (user_id);

do $$
declare t text;
begin
  foreach t in array array['property_sites', 'property_listings', 'property_price_changes', 'property_views', 'property_enquiries', 'property_requirements',
    'property_viewings', 'property_offers', 'property_deals', 'property_deal_steps', 'property_deal_shares'] loop
    execute format('alter table crm.%I enable row level security', t);
    execute format('revoke all on crm.%I from public, anon, authenticated', t);
  end loop;
end $$;

-- Small helpers -----------------------------------------------------------------------------------------------------------
create or replace function crm.property_text(p_data jsonb, p_key text) returns text
language sql immutable set search_path to '' as $$ select nullif(btrim(coalesce(p_data->>p_key, '')), '') $$;

create or replace function crm.property_words(p_data jsonb, p_key text, p_max int) returns text[]
language plpgsql immutable set search_path to '' as $$
declare v text[];
begin
  if p_data->p_key is null or jsonb_typeof(p_data->p_key) <> 'array' then return '{}'; end if;
  select coalesce(array_agg(btrim(x) order by n), '{}') into v from jsonb_array_elements_text(p_data->p_key) with ordinality e(x, n) where btrim(x) <> '' and length(x) <= 1000;
  if cardinality(v) > p_max then raise exception 'Use up to % entries', p_max; end if;
  return v;
end $$;

create or replace function crm.property_person(p_user uuid) returns text
language sql stable security definer set search_path to '' as $$
  select coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), nullif(btrim(u.raw_user_meta_data->>'name'), ''), split_part(u.email, '@', 1)) from auth.users u where u.id = p_user
$$;

-- Whose contacts this person may see: null means everyone's, the same rule as the access_own policy on crm.contacts
create or replace function crm.property_scope(p_tenant uuid) returns uuid[]
language plpgsql stable security definer set search_path to '' as $$
begin
  if p_tenant not in (select r.t from access.restricted_tenants('crm.view') r) then return null; end if;
  return array(select auth.uid() union select o.u from access.visible_owners('crm.view') o where o.t = p_tenant);
end $$;

-- The name, or a stand-in when the contact belongs to a colleague and this person sees only their own
create or replace function crm.property_named(p_name text, p_owner uuid, p_own uuid[]) returns text
language sql immutable set search_path to '' as $$ select case when p_own is null or p_owner = any (p_own) then p_name else 'A colleague’s contact' end $$;

create or replace function crm.property_check_contact(p_tenant uuid, p_contact uuid, p_message text) returns void
language plpgsql stable security definer set search_path to '' as $$
declare v_own uuid[] := crm.property_scope(p_tenant);
begin
  if p_contact is null or not exists (select 1 from crm.contacts c where c.id = p_contact and c.tenant_id = p_tenant and (v_own is null or c.owner_id = any (v_own))) then raise exception '%', p_message; end if;
end $$;

create or replace function crm.property_check_agent(p_tenant uuid, p_user uuid) returns void
language plpgsql stable security definer set search_path to '' as $$
begin
  if p_user is not null and not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = p_user) then raise exception 'Choose an agent from your team'; end if;
end $$;

-- What is still missing before a listing can go to market
create or replace function crm.property_missing(l crm.property_listings) returns text[]
language sql stable security definer set search_path to '' as $$
  select array_remove(array[
    case when l.price is null and not l.price_on_request then 'Add a price, or choose price on request' end,
    case when l.description is null then 'Write a description' end,
    case when cardinality(l.photos) = 0 then 'Add at least one photo' end,
    case when coalesce(s.require_permit, false) and l.permit_number is null then 'Add the advertising permit number' end,
    case when l.permit_ends < current_date then 'The advertising permit has run out' end,
    case when l.mandate_ends < current_date then 'The owner’s agreement has run out' end], null)
  from (select 1) one left join crm.property_sites s on s.tenant_id = l.tenant_id
$$;

create or replace function crm.property_card(l crm.property_listings, p_own uuid[] default null) returns jsonb
language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('id', l.id, 'number', l.number, 'title', l.title, 'kind', l.kind, 'property_type', l.property_type, 'status', l.status, 'is_private', l.is_private,
    'price', l.price, 'price_on_request', l.price_on_request, 'rent_period', l.rent_period, 'bedrooms', l.bedrooms, 'bathrooms', l.bathrooms, 'area_sqm', l.area_sqm,
    'area', l.area, 'city', l.city, 'photo', l.photos[1], 'photo_count', cardinality(l.photos), 'agent_id', l.agent_id, 'agent', crm.property_person(l.agent_id),
    'owner_id', l.owner_contact_id, 'owner', (select crm.property_named(c.name, c.owner_id, p_own) from crm.contacts c where c.id = l.owner_contact_id), 'permit_ends', l.permit_ends, 'mandate', l.mandate, 'mandate_ends', l.mandate_ends,
    'listed_on', l.listed_on, 'days_listed', case when l.listed_on is not null and l.status in ('available', 'under_offer') then current_date - l.listed_on end,
    'missing', to_jsonb(crm.property_missing(l)))
$$;

-- How well a listing fits what a buyer asked for: a score out of 100 with the reasons, or null when it can't fit.
-- Only what the buyer asked for counts, so a short wish list is not marked down for being short.
create or replace function crm.property_match(l crm.property_listings, r crm.property_requirements) returns jsonb
language plpgsql immutable set search_path to '' as $$
declare v_max numeric := 0; v numeric := 0; yes text[] := '{}'; no text[] := '{}'; f text; hit boolean; v_place text;
begin
  if l.kind <> r.kind then return null; end if;
  if l.price is not null and r.max_price is not null and l.price > r.max_price * 1.1 then return null; end if;
  if r.min_price is not null or r.max_price is not null then
    if l.price is null then no := no || 'Ask about the price'::text;
    else
      v_max := v_max + 40;
      if r.max_price is not null and l.price > r.max_price then v := v + 20; no := no || 'Up to 10% over budget'::text;
      elsif r.min_price is not null and l.price < r.min_price then v := v + 25; no := no || 'Below the price range'::text;
      else v := v + 40; yes := yes || 'In budget'::text; end if;
    end if;
  end if;
  if cardinality(r.places) > 0 then
    v_max := v_max + 25; hit := false;
    foreach v_place in array r.places loop
      if position(lower(v_place) in lower(concat_ws(' ', l.area, l.city, l.country))) > 0 then hit := true; yes := yes || ('In ' || v_place); exit; end if;
    end loop;
    if hit then v := v + 25; else no := no || 'Different area'::text; end if;
  end if;
  if r.min_bedrooms is not null then
    v_max := v_max + 15;
    if coalesce(l.bedrooms, 0) >= r.min_bedrooms then v := v + 15; yes := yes || (l.bedrooms || ' bedrooms');
    elsif coalesce(l.bedrooms, 0) = r.min_bedrooms - 1 then v := v + 6; no := no || 'One bedroom short'::text;
    else no := no || 'Too few bedrooms'::text; end if;
  end if;
  if cardinality(r.types) > 0 then
    v_max := v_max + 10;
    if l.property_type = any (r.types) then v := v + 10; yes := yes || initcap(l.property_type); else no := no || 'Different type'::text; end if;
  end if;
  if r.min_area_sqm is not null then
    v_max := v_max + 10;
    if l.area_sqm >= r.min_area_sqm then v := v + 10; yes := yes || 'Large enough'::text; else no := no || 'Smaller than asked'::text; end if;
  end if;
  foreach f in array r.must_haves loop
    v_max := v_max + 5;
    if exists (select 1 from unnest(l.features) x where position(lower(f) in lower(x)) > 0) or position(lower(f) in lower(coalesce(l.description, ''))) > 0
      then v := v + 5; yes := yes || f; else no := no || ('No mention of ' || f); end if;
  end loop;
  return jsonb_build_object('score', case when v_max = 0 then 50 else round(100 * v / v_max) end, 'yes', to_jsonb(yes), 'no', to_jsonb(no));
end $$;

-- Listings ----------------------------------------------------------------------------------------------------------------
create or replace function crm.property_listings_overview(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_own uuid[] := crm.property_scope(p_tenant);
begin
  perform crm.require_property_read(p_tenant);
  return jsonb_build_object(
    'currency', accounting.base_currency(p_tenant),
    'listings', coalesce((select jsonb_agg(crm.property_card(l, v_own) order by l.number desc) from (select * from crm.property_listings where tenant_id = p_tenant order by number desc limit 1000) l), '[]'),
    'agents', coalesce((select jsonb_agg(jsonb_build_object('id', m.user_id, 'name', crm.property_person(m.user_id)) order by crm.property_person(m.user_id))
      from public.tenant_members m where m.tenant_id = p_tenant and m.role <> 'viewer'), '[]'),
    'units', coalesce((select jsonb_agg(jsonb_build_object('id', u.id, 'name', p.name || ' · ' || u.name) order by p.name, u.name)
      from (select * from accounting.rental_units where tenant_id = p_tenant order by name limit 1000) u join accounting.rental_properties p on p.id = u.property_id), '[]'));
end $$;

create or replace function crm.get_property_listing(p_tenant uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare l crm.property_listings; v_own uuid[] := crm.property_scope(p_tenant);
begin
  perform crm.require_property_read(p_tenant);
  select * into l from crm.property_listings where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Listing not found'; end if;
  return to_jsonb(l) - 'tenant_id' || jsonb_build_object('currency', accounting.base_currency(p_tenant), 'agent', crm.property_person(l.agent_id), 'missing', to_jsonb(crm.property_missing(l)),
    'owner', (select crm.property_named(c.name, c.owner_id, v_own) from crm.contacts c where c.id = l.owner_contact_id),
    'unit', (select p.name || ' · ' || u.name from accounting.rental_units u join accounting.rental_properties p on p.id = u.property_id where u.id = l.unit_id),
    'site', (select jsonb_build_object('slug', s.slug, 'enabled', s.enabled) from crm.property_sites s where s.tenant_id = p_tenant),
    'company', (select coalesce(s.name, t.name) from public.tenants t left join crm.property_sites s on s.tenant_id = t.id where t.id = p_tenant),
    'deal_id', (select d.id from crm.property_deals d where d.listing_id = l.id and d.status <> 'cancelled' order by d.created_at desc limit 1),
    'prices', coalesce((select jsonb_agg(jsonb_build_object('old', c.old_price, 'new', c.new_price, 'at', c.changed_at) order by c.changed_at desc) from crm.property_price_changes c where c.listing_id = l.id), '[]'),
    'views', jsonb_build_object('total', (select coalesce(sum(views), 0) from crm.property_views where listing_id = l.id),
      'last_30', (select coalesce(sum(views), 0) from crm.property_views where listing_id = l.id and day > current_date - 30)),
    'enquiries', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'contact_id', c.id, 'name', crm.property_named(c.name, c.owner_id, v_own), 'message', case when v_own is null or c.owner_id = any (v_own) then e.message end, 'wants_viewing', e.wants_viewing, 'at', e.created_at) order by e.created_at desc)
      from crm.property_enquiries e join crm.contacts c on c.id = e.contact_id where e.listing_id = l.id), '[]'),
    'viewings', coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'contact_id', c.id, 'name', crm.property_named(c.name, c.owner_id, v_own), 'starts_at', v.starts_at, 'status', v.status, 'interest', v.interest, 'feedback', v.feedback, 'agent', crm.property_person(v.agent_id)) order by v.starts_at desc)
      from crm.property_viewings v join crm.contacts c on c.id = v.contact_id where v.listing_id = l.id), '[]'),
    'offers', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'contact_id', c.id, 'name', crm.property_named(c.name, c.owner_id, v_own), 'amount', o.amount, 'finance', o.finance, 'conditions', case when v_own is null or c.owner_id = any (v_own) then o.conditions end, 'good_until', o.good_until, 'status', o.status, 'history', case when v_own is null or c.owner_id = any (v_own) then o.history else (select coalesce(jsonb_agg(h - 'note'), '[]') from jsonb_array_elements(o.history) h) end, 'at', o.created_at) order by o.amount desc)
      from crm.property_offers o join crm.contacts c on c.id = o.contact_id where o.listing_id = l.id), '[]'),
    'matches', coalesce((select jsonb_agg(m order by (m->>'score')::int desc) from (
      select crm.property_match(l, r) || jsonb_build_object('requirement_id', r.id, 'contact_id', c.id, 'name', c.name, 'finance', r.finance) m
      from crm.property_requirements r join crm.contacts c on c.id = r.contact_id where r.tenant_id = p_tenant and r.active and (v_own is null or c.owner_id = any (v_own)) and crm.property_match(l, r) is not null
      order by (crm.property_match(l, r)->>'score')::int desc limit 50) x), '[]'));
end $$;

create or replace function crm.save_property_listing(p_tenant uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path to '' as $$
declare old crm.property_listings; n crm.property_listings; v_url text;
begin
  perform crm.require_property_edit(p_tenant);
  if p_data is null or jsonb_typeof(p_data) <> 'object' then raise exception 'Nothing to save'; end if;
  if p_id is not null then
    select * into old from crm.property_listings where id = p_id and tenant_id = p_tenant for update;
    if not found then raise exception 'Listing not found'; end if;
  end if;
  n := old;
  n.title := crm.property_text(p_data, 'title');
  if n.title is null then raise exception 'Give the property a name'; end if;
  n.kind := coalesce(crm.property_text(p_data, 'kind'), 'sale');
  n.property_type := coalesce(crm.property_text(p_data, 'property_type'), 'apartment');
  n.is_private := coalesce((crm.property_text(p_data, 'is_private'))::boolean, false);
  n.price := round((crm.property_text(p_data, 'price'))::numeric, 2);
  if n.price <= 0 then raise exception 'Enter a price above zero, or leave it empty'; end if;
  n.price_on_request := coalesce((crm.property_text(p_data, 'price_on_request'))::boolean, false);
  n.rent_period := case when n.kind = 'rent' then coalesce(crm.property_text(p_data, 'rent_period'), 'year') end;
  n.bedrooms := (crm.property_text(p_data, 'bedrooms'))::int;
  n.bathrooms := (crm.property_text(p_data, 'bathrooms'))::numeric;
  n.parking := (crm.property_text(p_data, 'parking'))::int;
  n.area_sqm := (crm.property_text(p_data, 'area_sqm'))::numeric;
  n.plot_sqm := (crm.property_text(p_data, 'plot_sqm'))::numeric;
  n.year_built := (crm.property_text(p_data, 'year_built'))::int;
  n.floor := crm.property_text(p_data, 'floor');
  n.furnishing := crm.property_text(p_data, 'furnishing');
  n.tenure := crm.property_text(p_data, 'tenure');
  n.service_charge := (crm.property_text(p_data, 'service_charge'))::numeric;
  n.ready_on := (crm.property_text(p_data, 'ready_on'))::date;
  n.address := crm.property_text(p_data, 'address'); n.area := crm.property_text(p_data, 'area');
  n.city := crm.property_text(p_data, 'city'); n.country := crm.property_text(p_data, 'country');
  n.headline := crm.property_text(p_data, 'headline'); n.description := crm.property_text(p_data, 'description');
  n.features := crm.property_words(p_data, 'features', 60);
  n.photos := crm.property_words(p_data, 'photos', 40);
  n.floor_plans := crm.property_words(p_data, 'floor_plans', 10);
  foreach v_url in array n.photos || n.floor_plans loop
    if v_url !~ '^https?://' then raise exception 'Photo links have to start with https://'; end if;
  end loop;
  n.film_url := crm.property_text(p_data, 'film_url'); n.tour_url := crm.property_text(p_data, 'tour_url');
  if n.film_url !~ '^https://' or n.tour_url !~ '^https://' then raise exception 'Film and tour links have to start with https://'; end if;
  n.permit_number := crm.property_text(p_data, 'permit_number'); n.permit_ends := (crm.property_text(p_data, 'permit_ends'))::date;
  n.mandate := coalesce(crm.property_text(p_data, 'mandate'), 'open'); n.mandate_ends := (crm.property_text(p_data, 'mandate_ends'))::date;
  n.commission_percent := (crm.property_text(p_data, 'commission_percent'))::numeric;
  n.owner_contact_id := (crm.property_text(p_data, 'owner_contact_id'))::uuid;
  if n.owner_contact_id is distinct from old.owner_contact_id and n.owner_contact_id is not null then perform crm.property_check_contact(p_tenant, n.owner_contact_id, 'Choose the owner from your contacts'); end if;
  if p_data ? 'agent_id' then n.agent_id := (crm.property_text(p_data, 'agent_id'))::uuid; end if; -- left out means no change, so an agent never loses a listing by accident
  if n.agent_id is distinct from old.agent_id then perform crm.property_check_agent(p_tenant, n.agent_id); end if;
  n.unit_id := (crm.property_text(p_data, 'unit_id'))::uuid;
  if n.unit_id is not null and not exists (select 1 from accounting.rental_units where id = n.unit_id and tenant_id = p_tenant) then raise exception 'Unit not found'; end if;
  n.private_note := crm.property_text(p_data, 'private_note');
  n.updated_at := now();

  if p_id is null then
    perform pg_advisory_xact_lock(hashtextextended(p_tenant::text, 91001));
    n.id := gen_random_uuid(); n.tenant_id := p_tenant; n.status := 'draft'; n.created_by := auth.uid(); n.created_at := now();
    if not (p_data ? 'agent_id') then n.agent_id := auth.uid(); end if;
    select coalesce(max(number), 1000) + 1 into n.number from crm.property_listings where tenant_id = p_tenant;
    insert into crm.property_listings select n.*;
    return n.id;
  end if;

  -- A listing already on the market has to stay fit to be there
  if n.status = 'available' and cardinality(crm.property_missing(n)) > 0 then
    raise exception 'This listing is on the market. %. Take it off the market first, or fix that.', (crm.property_missing(n))[1];
  end if;
  update crm.property_listings l set (title, kind, property_type, is_private, price, price_on_request, rent_period, bedrooms, bathrooms, parking, area_sqm, plot_sqm, year_built, floor, furnishing, tenure,
      service_charge, ready_on, address, area, city, country, headline, description, features, photos, floor_plans, film_url, tour_url, permit_number, permit_ends, mandate, mandate_ends,
      commission_percent, owner_contact_id, agent_id, unit_id, private_note, updated_at)
    = (n.title, n.kind, n.property_type, n.is_private, n.price, n.price_on_request, n.rent_period, n.bedrooms, n.bathrooms, n.parking, n.area_sqm, n.plot_sqm, n.year_built, n.floor, n.furnishing, n.tenure,
      n.service_charge, n.ready_on, n.address, n.area, n.city, n.country, n.headline, n.description, n.features, n.photos, n.floor_plans, n.film_url, n.tour_url, n.permit_number, n.permit_ends, n.mandate, n.mandate_ends,
      n.commission_percent, n.owner_contact_id, n.agent_id, n.unit_id, n.private_note, n.updated_at)
    where l.id = p_id;
  if n.price is distinct from old.price then
    insert into crm.property_price_changes (tenant_id, listing_id, old_price, new_price, changed_by) values (p_tenant, p_id, old.price, n.price, auth.uid());
  end if;
  return p_id;
end $$;

create or replace function crm.set_property_listing_status(p_tenant uuid, p_id uuid, p_status text) returns void
language plpgsql security definer set search_path to '' as $$
declare l crm.property_listings; v_missing text[];
begin
  perform crm.require_property_edit(p_tenant);
  select * into l from crm.property_listings where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Listing not found'; end if;
  if p_status is null or p_status not in ('draft', 'available', 'withdrawn') then raise exception 'Choose draft, on the market or withdrawn. The rest follows the deal.'; end if;
  if exists (select 1 from crm.property_deals where listing_id = l.id and status = 'open') then raise exception 'This property has a deal in progress. Finish or cancel the deal first.'; end if;
  if p_status = 'available' then
    v_missing := crm.property_missing(l);
    if cardinality(v_missing) > 0 then raise exception 'Not ready for the market: %', array_to_string(v_missing, '. '); end if;
  end if;
  update crm.property_listings set status = p_status, updated_at = now(),
    listed_on = case when p_status = 'available' and (listed_on is null or status = 'closed') then current_date else listed_on end where id = l.id;
end $$;

create or replace function crm.delete_property_listing(p_tenant uuid, p_id uuid) returns void
language plpgsql security definer set search_path to '' as $$
declare l crm.property_listings;
begin
  perform crm.require_property_manage(p_tenant);
  select * into l from crm.property_listings where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Listing not found'; end if;
  if l.status <> 'draft' or exists (select 1 from crm.property_offers where listing_id = l.id) or exists (select 1 from crm.property_viewings where listing_id = l.id)
    or exists (select 1 from crm.property_enquiries where listing_id = l.id) or exists (select 1 from crm.property_deals where listing_id = l.id) then
    raise exception 'Only an unused draft can be deleted. Withdraw this listing instead, so its history is kept.';
  end if;
  delete from crm.property_listings where id = l.id;
end $$;

-- Buyers and tenants looking ----------------------------------------------------------------------------------------------
create or replace function crm.property_buyers_overview(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_own uuid[] := crm.property_scope(p_tenant);
begin
  perform crm.require_property_read(p_tenant);
  return jsonb_build_object('currency', accounting.base_currency(p_tenant),
    'buyers', coalesce((select jsonb_agg(to_jsonb(r) - 'tenant_id' || jsonb_build_object('name', c.name, 'agent', crm.property_person(r.agent_id),
        'viewings', (select count(*) from crm.property_viewings v where v.contact_id = c.id and v.tenant_id = p_tenant and v.status = 'done'),
        'matches', coalesce((select jsonb_agg(m order by (m->>'score')::int desc) from (
          select crm.property_match(l, r) || jsonb_build_object('listing_id', l.id, 'number', l.number, 'title', l.title, 'photo', l.photos[1], 'price', l.price, 'price_on_request', l.price_on_request, 'is_private', l.is_private) m
          from crm.property_listings l where l.tenant_id = p_tenant and l.status = 'available' and crm.property_match(l, r) is not null
          order by (crm.property_match(l, r)->>'score')::int desc limit 6) x), '[]')) order by r.active desc, r.updated_at desc)
      from (select q.* from crm.property_requirements q join crm.contacts k on k.id = q.contact_id where q.tenant_id = p_tenant and (v_own is null or k.owner_id = any (v_own)) order by q.active desc, q.updated_at desc limit 300) r join crm.contacts c on c.id = r.contact_id), '[]'));
end $$;

create or replace function crm.save_property_buyer(p_tenant uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v_id uuid; old crm.property_requirements; v_contact uuid := (crm.property_text(p_data, 'contact_id'))::uuid; v_types text[] := crm.property_words(p_data, 'types', 13);
  v_min numeric := (crm.property_text(p_data, 'min_price'))::numeric; v_max numeric := (crm.property_text(p_data, 'max_price'))::numeric; v_agent uuid := (crm.property_text(p_data, 'agent_id'))::uuid;
begin
  perform crm.require_property_edit(p_tenant);
  perform crm.property_check_contact(p_tenant, v_contact, 'Choose the person from your contacts');
  if p_id is not null then
    select * into old from crm.property_requirements where id = p_id and tenant_id = p_tenant for update;
    if not found then raise exception 'Buyer not found'; end if;
    perform crm.property_check_contact(p_tenant, old.contact_id, 'Buyer not found');
  end if;
  if not (p_data ? 'agent_id') then v_agent := case when p_id is null then auth.uid() else old.agent_id end; end if;
  if v_agent is distinct from old.agent_id then perform crm.property_check_agent(p_tenant, v_agent); end if; -- someone who left the team can stay on old records
  if v_min > v_max then raise exception 'The lowest price has to be below the highest'; end if;
  if p_id is null then
    insert into crm.property_requirements (tenant_id, contact_id, kind, agent_id) values (p_tenant, v_contact, coalesce(crm.property_text(p_data, 'kind'), 'sale'), v_agent) returning id into v_id;
  else
    v_id := old.id;
  end if;
  update crm.property_requirements set contact_id = v_contact, kind = coalesce(crm.property_text(p_data, 'kind'), 'sale'), min_price = v_min, max_price = v_max,
    min_bedrooms = (crm.property_text(p_data, 'min_bedrooms'))::int, min_area_sqm = (crm.property_text(p_data, 'min_area_sqm'))::numeric, types = v_types,
    places = crm.property_words(p_data, 'places', 20), must_haves = crm.property_words(p_data, 'must_haves', 20), finance = coalesce(crm.property_text(p_data, 'finance'), 'unknown'),
    timing = crm.property_text(p_data, 'timing'), note = crm.property_text(p_data, 'note'), active = coalesce((crm.property_text(p_data, 'active'))::boolean, true),
    agent_id = v_agent, updated_at = now() where id = v_id;
  return v_id;
end $$;

create or replace function crm.delete_property_buyer(p_tenant uuid, p_id uuid) returns void
language plpgsql security definer set search_path to '' as $$
begin
  perform crm.require_property_edit(p_tenant);
  perform crm.property_check_contact(p_tenant, (select contact_id from crm.property_requirements where id = p_id and tenant_id = p_tenant), 'Buyer not found');
  delete from crm.property_requirements where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Buyer not found'; end if;
end $$;

-- Viewings ----------------------------------------------------------------------------------------------------------------
create or replace function crm.property_viewings_overview(p_tenant uuid, p_from date default null, p_to date default null) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_from date := coalesce(p_from, current_date - 30); v_to date := coalesce(p_to, current_date + 60); v_own uuid[] := crm.property_scope(p_tenant);
begin
  perform crm.require_property_read(p_tenant);
  return jsonb_build_object('viewings', coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'listing_id', l.id, 'number', l.number, 'title', l.title, 'photo', l.photos[1], 'address', concat_ws(', ', l.address, l.area, l.city),
      'contact_id', c.id, 'name', crm.property_named(c.name, c.owner_id, v_own), 'phone', case when v_own is null or c.owner_id = any (v_own) then c.phone end, 'agent_id', v.agent_id, 'agent', crm.property_person(v.agent_id), 'starts_at', v.starts_at, 'minutes', v.minutes, 'status', v.status, 'note', case when v_own is null or c.owner_id = any (v_own) then v.note end,
      'interest', v.interest, 'feedback', v.feedback, 'needs_feedback', v.status = 'booked' and v.starts_at + make_interval(mins => v.minutes) < now()) order by v.starts_at)
    from crm.property_viewings v join crm.property_listings l on l.id = v.listing_id join crm.contacts c on c.id = v.contact_id
    where v.tenant_id = p_tenant and v.starts_at >= v_from - 1 and v.starts_at < v_to + 2), '[]'));
end $$;

create or replace function crm.save_property_viewing(p_tenant uuid, p_id uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v_id uuid; old crm.property_viewings; v_listing uuid := (crm.property_text(p_data, 'listing_id'))::uuid; v_contact uuid := (crm.property_text(p_data, 'contact_id'))::uuid;
  v_agent uuid := (crm.property_text(p_data, 'agent_id'))::uuid; v_at timestamptz := (crm.property_text(p_data, 'starts_at'))::timestamptz;
  v_mins int := coalesce((crm.property_text(p_data, 'minutes'))::int, 45); l crm.property_listings; v_clash text; v_own uuid[] := crm.property_scope(p_tenant);
begin
  perform crm.require_property_edit(p_tenant);
  if v_at is null then raise exception 'Choose the date and time'; end if;
  if v_mins not between 10 and 480 then raise exception 'A viewing lasts between 10 minutes and 8 hours'; end if;
  select * into l from crm.property_listings where id = v_listing and tenant_id = p_tenant;
  if not found then raise exception 'Choose the property'; end if;
  if p_id is null and l.status not in ('available', 'under_offer') then raise exception 'This property is not on the market'; end if;
  if p_id is not null then select * into old from crm.property_viewings where id = p_id and tenant_id = p_tenant; end if;
  if not (p_data ? 'agent_id') then v_agent := case when p_id is null then auth.uid() else old.agent_id end; end if;
  if v_contact is null or v_contact is distinct from old.contact_id then perform crm.property_check_contact(p_tenant, v_contact, 'Choose the person from your contacts'); end if;
  if v_agent is distinct from old.agent_id then perform crm.property_check_agent(p_tenant, v_agent); end if;
  perform pg_advisory_xact_lock(hashtextextended(p_tenant::text, 91002));
  -- An agent can't be in two places, and two clients should never meet at the same door
  select case when v.agent_id = v_agent then format('%s already has a viewing then', coalesce(crm.property_person(v_agent), 'That agent')) else 'Someone else is viewing this property then' end into v_clash
    from crm.property_viewings v where v.tenant_id = p_tenant and v.status = 'booked' and v.id is distinct from p_id and (v.agent_id = v_agent or v.listing_id = l.id)
      and v.starts_at < v_at + make_interval(mins => v_mins) and v.starts_at + make_interval(mins => v.minutes) > v_at limit 1;
  if v_clash is not null then raise exception '%. Choose another time.', v_clash; end if;
  if p_id is null then
    insert into crm.property_viewings (tenant_id, listing_id, contact_id, agent_id, starts_at, minutes, note, created_by)
      values (p_tenant, l.id, v_contact, v_agent, v_at, v_mins, crm.property_text(p_data, 'note'), auth.uid()) returning id into v_id;
    insert into crm.activities (tenant_id, kind, subject, contact_id, owner_id) values (p_tenant, 'note', left('Viewing booked: ' || l.title, 300), v_contact, coalesce(v_agent, auth.uid()));
    update crm.property_enquiries set handled_at = now() where tenant_id = p_tenant and contact_id = v_contact and listing_id = l.id and handled_at is null;
  else
    update crm.property_viewings set listing_id = l.id, contact_id = v_contact, agent_id = v_agent, starts_at = v_at, minutes = v_mins,
      -- Someone who can't see a colleague's note can't wipe it either
      note = case when v_contact = old.contact_id and not exists (select 1 from crm.contacts c where c.id = v_contact and (v_own is null or c.owner_id = any (v_own))) then old.note else crm.property_text(p_data, 'note') end
      where id = p_id and tenant_id = p_tenant and status = 'booked' returning id into v_id;
    if v_id is null then raise exception 'Only a booked viewing can be changed'; end if;
  end if;
  return v_id;
end $$;

create or replace function crm.record_property_viewing(p_tenant uuid, p_id uuid, p_status text, p_interest int default null, p_feedback text default null) returns void
language plpgsql security definer set search_path to '' as $$
declare v crm.property_viewings;
begin
  perform crm.require_property_edit(p_tenant);
  if p_status is null or p_status not in ('done', 'cancelled', 'no_show') then raise exception 'Choose what happened'; end if;
  select * into v from crm.property_viewings where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Viewing not found'; end if;
  if p_status = 'done' and v.starts_at > now() then raise exception 'This viewing has not happened yet'; end if;
  update crm.property_viewings set status = p_status, interest = case when p_status = 'done' then p_interest end, feedback = nullif(btrim(coalesce(p_feedback, '')), '') where id = v.id;
end $$;

-- Offers ------------------------------------------------------------------------------------------------------------------
create or replace function crm.add_property_offer(p_tenant uuid, p_data jsonb) returns uuid
language plpgsql security definer set search_path to '' as $$
declare l crm.property_listings; v_contact uuid := (crm.property_text(p_data, 'contact_id'))::uuid; v_amount numeric := round((crm.property_text(p_data, 'amount'))::numeric, 2); v_id uuid; v_until date := (crm.property_text(p_data, 'good_until'))::date;
begin
  perform crm.require_property_edit(p_tenant);
  select * into l from crm.property_listings where id = (crm.property_text(p_data, 'listing_id'))::uuid and tenant_id = p_tenant;
  if not found then raise exception 'Choose the property'; end if;
  if l.status not in ('available', 'under_offer') then raise exception 'This property is not on the market'; end if;
  perform crm.property_check_contact(p_tenant, v_contact, 'Choose the buyer from your contacts');
  if v_contact = l.owner_contact_id then raise exception 'The owner can’t make an offer on their own property'; end if;
  if v_amount is null or v_amount <= 0 then raise exception 'Enter the amount offered'; end if;
  if v_until < current_date - 1 then raise exception 'The offer has to be open until today or later'; end if;
  insert into crm.property_offers (tenant_id, listing_id, contact_id, amount, finance, conditions, good_until, history, created_by)
    values (p_tenant, l.id, v_contact, v_amount, coalesce(crm.property_text(p_data, 'finance'), 'unknown'), crm.property_text(p_data, 'conditions'), v_until,
      jsonb_build_array(jsonb_build_object('what', 'offered', 'amount', v_amount, 'at', now(), 'by', crm.property_person(auth.uid()))), auth.uid()) returning id into v_id;
  insert into crm.activities (tenant_id, kind, subject, contact_id, owner_id) values (p_tenant, 'note', left('Made an offer on ' || l.title, 300), v_contact, auth.uid());
  return v_id;
end $$;

-- p_action: counter (the owner asks for more), raise (the buyer changes the offer), accept, decline, withdraw
create or replace function crm.answer_property_offer(p_tenant uuid, p_id uuid, p_action text, p_amount numeric default null, p_note text default null, p_good_until date default null) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare o crm.property_offers; l crm.property_listings; v_deal uuid; v_amount numeric := round(p_amount, 2); v_step text; n int := 0; v_steps text[]; v_note text := nullif(left(btrim(coalesce(p_note, '')), 500), '');
begin
  perform crm.require_property_edit(p_tenant);
  select * into o from crm.property_offers where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Offer not found'; end if;
  -- The listing is locked first, always, so two people can't accept two offers at once
  select * into l from crm.property_listings where id = o.listing_id for update;
  select * into o from crm.property_offers where id = p_id for update;
  if o.status not in ('open', 'countered') then raise exception 'This offer is already %', o.status; end if;
  if p_action is null or p_action not in ('counter', 'raise', 'accept', 'decline', 'withdraw') then raise exception 'Choose what to do with the offer'; end if;
  if p_action in ('counter', 'raise') and (v_amount is null or v_amount <= 0) then raise exception 'Enter the new amount'; end if;
  if p_action = 'raise' and p_good_until < current_date - 1 then raise exception 'The offer has to be open until today or later'; end if;
  if p_action = 'accept' then
    if exists (select 1 from crm.property_deals where listing_id = l.id and status = 'open') then raise exception 'Another offer on this property is already accepted. Cancel that deal first.'; end if;
    if l.status not in ('available', 'under_offer') then raise exception 'This property is not on the market'; end if;
    if o.good_until < current_date - 1 then raise exception 'This offer ran out on %. If the buyer renews it, add that as a new figure first.', to_char(o.good_until, 'FMDD Mon YYYY'); end if;
  end if;
  -- After a counter-offer the agreed price is the amount given when accepting, else the last figure on the table
  if p_action = 'accept' and v_amount is null then v_amount := coalesce((select (h->>'amount')::numeric from jsonb_array_elements(o.history) with ordinality e(h, k) where h->>'amount' is not null order by k desc limit 1), o.amount); end if;
  if v_amount <= 0 then raise exception 'Enter an amount above zero'; end if;
  update crm.property_offers set
    status = case p_action when 'counter' then 'countered' when 'raise' then 'open' when 'accept' then 'accepted' when 'decline' then 'declined' else 'withdrawn' end,
    amount = case when p_action in ('raise', 'accept') then v_amount else amount end, good_until = case when p_action = 'raise' then p_good_until else good_until end, updated_at = now(),
    history = history || jsonb_build_object('what', p_action, 'amount', case when p_action in ('counter', 'raise', 'accept') then v_amount end, 'note', v_note, 'at', now(), 'by', crm.property_person(auth.uid()))
    where id = o.id;
  if p_action <> 'accept' then return jsonb_build_object('deal_id', null); end if;

  insert into crm.property_deals (tenant_id, listing_id, offer_id, buyer_contact_id, price, commission, created_by)
    values (p_tenant, l.id, o.id, o.contact_id, v_amount, round(v_amount * coalesce(l.commission_percent, 0) / 100, 2), auth.uid()) returning id into v_deal;
  v_steps := case when l.kind = 'sale' then array['!Buyer’s ID checked', '!Owner’s ID and title checked', '!Source of funds checked', 'Deposit received'] || case when o.finance = 'mortgage' then array['!Mortgage approved'] else '{}'::text[] end
      || array['!Sale agreement signed', 'Survey or snagging done', '!Ownership transferred', 'Keys handed over']
    else array['!Tenant’s ID checked', 'References checked', '!Tenancy agreement signed', '!Deposit and first rent received', 'Move-in condition recorded', 'Keys handed over'] end;
  foreach v_step in array v_steps loop
    n := n + 1;
    insert into crm.property_deal_steps (tenant_id, deal_id, position, name, required) values (p_tenant, v_deal, n, ltrim(v_step, '!'), v_step like '!%');
  end loop;
  update crm.property_listings set status = 'under_offer', updated_at = now() where id = l.id;
  return jsonb_build_object('deal_id', v_deal);
end $$;

-- Deals -------------------------------------------------------------------------------------------------------------------
create or replace function crm.property_deals_overview(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_own uuid[] := crm.property_scope(p_tenant);
begin
  perform crm.require_property_read(p_tenant);
  return jsonb_build_object('currency', accounting.base_currency(p_tenant),
    'offers', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'listing_id', l.id, 'number', l.number, 'title', l.title, 'photo', l.photos[1], 'asking', l.price, 'contact_id', c.id, 'name', crm.property_named(c.name, c.owner_id, v_own), 'amount', o.amount,
        'finance', o.finance, 'conditions', case when v_own is null or c.owner_id = any (v_own) then o.conditions end, 'good_until', o.good_until, 'status', o.status, 'history', case when v_own is null or c.owner_id = any (v_own) then o.history else (select coalesce(jsonb_agg(h - 'note'), '[]') from jsonb_array_elements(o.history) h) end, 'at', o.created_at) order by o.updated_at desc)
      from crm.property_offers o join crm.property_listings l on l.id = o.listing_id join crm.contacts c on c.id = o.contact_id where o.tenant_id = p_tenant and o.status in ('open', 'countered')), '[]'),
    'deals', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'listing_id', l.id, 'number', l.number, 'title', l.title, 'photo', l.photos[1], 'kind', l.kind, 'buyer', crm.property_named(c.name, c.owner_id, v_own), 'price', d.price, 'commission', d.commission,
        'status', d.status, 'target_date', d.target_date, 'completed_on', d.completed_on, 'agent', crm.property_person(l.agent_id),
        'steps', (select count(*) from crm.property_deal_steps s where s.deal_id = d.id), 'done', (select count(*) from crm.property_deal_steps s where s.deal_id = d.id and s.done_at is not null),
        'next', (select s.name from crm.property_deal_steps s where s.deal_id = d.id and s.done_at is null order by s.position limit 1)) order by d.status = 'open' desc, d.updated_at desc)
      from (select * from crm.property_deals where tenant_id = p_tenant order by status = 'open' desc, updated_at desc limit 500) d join crm.property_listings l on l.id = d.listing_id join crm.contacts c on c.id = d.buyer_contact_id), '[]'));
end $$;

create or replace function crm.get_property_deal(p_tenant uuid, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare d crm.property_deals; l crm.property_listings; v_own uuid[] := crm.property_scope(p_tenant);
begin
  perform crm.require_property_read(p_tenant);
  select * into d from crm.property_deals where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Deal not found'; end if;
  select * into l from crm.property_listings where id = d.listing_id;
  return to_jsonb(d) - 'tenant_id' || jsonb_build_object('currency', accounting.base_currency(p_tenant), 'listing', crm.property_card(l, v_own), 'buyer', (select crm.property_named(c.name, c.owner_id, v_own) from crm.contacts c where c.id = d.buyer_contact_id),
    'invoice', (select jsonb_build_object('id', i.id, 'number', i.invoice_number, 'status', i.status) from accounting.invoices i where i.id = d.invoice_id),
    'steps', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'required', s.required, 'due_on', s.due_on, 'done_at', s.done_at, 'done_by', crm.property_person(s.done_by)) order by s.position) from crm.property_deal_steps s where s.deal_id = d.id), '[]'),
    'shares', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'person', s.person, 'user_id', s.user_id, 'percent', s.percent, 'amount', round(d.commission * s.percent / 100, 2), 'paid_on', s.paid_on) order by s.person) from crm.property_deal_shares s where s.deal_id = d.id), '[]'));
end $$;

create or replace function crm.set_property_deal_step(p_tenant uuid, p_step uuid, p_done boolean, p_due date default null) returns void
language plpgsql security definer set search_path to '' as $$
begin
  perform crm.require_property_edit(p_tenant);
  update crm.property_deal_steps s set done_at = case when p_done then coalesce(s.done_at, now()) end, done_by = case when p_done then coalesce(s.done_by, auth.uid()) end, due_on = p_due
    from crm.property_deals d where s.id = p_step and s.tenant_id = p_tenant and d.id = s.deal_id and d.status = 'open';
  if not found then raise exception 'This deal is closed, so its steps can’t change'; end if;
end $$;

create or replace function crm.add_property_deal_step(p_tenant uuid, p_deal uuid, p_name text, p_required boolean default false) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform crm.require_property_edit(p_tenant);
  if btrim(coalesce(p_name, '')) = '' then raise exception 'Name the step'; end if;
  perform 1 from crm.property_deals where id = p_deal and tenant_id = p_tenant and status = 'open' for update;
  if not found then raise exception 'This deal is closed, so its steps can’t change'; end if;
  if (select count(*) from crm.property_deal_steps where deal_id = p_deal) >= 60 then raise exception 'A deal can have up to 60 steps'; end if;
  insert into crm.property_deal_steps (tenant_id, deal_id, position, name, required)
    values (p_tenant, p_deal, (select coalesce(max(position), 0) + 1 from crm.property_deal_steps where deal_id = p_deal), left(btrim(p_name), 160), coalesce(p_required, false)) returning id into v_id;
  return v_id;
end $$;

-- p_data: commission, commission_from, target_date, shares [{id, person, user_id, percent}]. Shares already paid can't change.
create or replace function crm.save_property_deal(p_tenant uuid, p_id uuid, p_data jsonb) returns void
language plpgsql security definer set search_path to '' as $$
declare d crm.property_deals; s jsonb; v_total numeric := 0; v_pct numeric; v_user uuid; v_known uuid[]; v_comm numeric := round((crm.property_text(p_data, 'commission'))::numeric, 2);
begin
  perform crm.require_property_manage(p_tenant);
  select * into d from crm.property_deals where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Deal not found'; end if;
  if d.status = 'cancelled' then raise exception 'This deal is cancelled'; end if;
  if v_comm is null or v_comm < 0 then raise exception 'Enter the commission, or 0'; end if;
  if v_comm > d.price then raise exception 'The commission is more than the price'; end if;
  if v_comm <> d.commission and (d.invoice_id is not null or exists (select 1 from crm.property_deal_shares where deal_id = d.id and paid_on is not null)) then
    raise exception 'The commission is already invoiced or shared out, so it can’t change'; end if;
  update crm.property_deals set commission = v_comm, commission_from = coalesce(crm.property_text(p_data, 'commission_from'), commission_from), target_date = (crm.property_text(p_data, 'target_date'))::date, updated_at = now() where id = d.id;
  if jsonb_typeof(p_data->'shares') = 'array' then
    v_known := array(select user_id from crm.property_deal_shares where deal_id = d.id and user_id is not null);
    delete from crm.property_deal_shares where deal_id = d.id and paid_on is null;
    select coalesce(sum(percent), 0) into v_total from crm.property_deal_shares where deal_id = d.id;
    for s in select * from jsonb_array_elements(p_data->'shares') loop
      -- Paid shares were kept above. The database decides which those are: the form may be older than the payment.
      if exists (select 1 from crm.property_deal_shares where deal_id = d.id and paid_on is not null and id::text = s->>'id') then continue; end if;
      v_pct := nullif(s->>'percent', '')::numeric; v_user := nullif(s->>'user_id', '')::uuid;
      if v_pct is null or v_pct <= 0 then raise exception 'Give each person a share above zero'; end if;
      if btrim(coalesce(s->>'person', '')) = '' then raise exception 'Name each person'; end if;
      if not coalesce(v_user = any (v_known), false) then perform crm.property_check_agent(p_tenant, v_user); end if;
      v_total := v_total + v_pct;
      insert into crm.property_deal_shares (tenant_id, deal_id, person, user_id, percent) values (p_tenant, d.id, left(btrim(s->>'person'), 120), v_user, v_pct);
    end loop;
    if v_total > 100 then raise exception 'The shares add up to %, more than the whole commission', round(v_total, 2) || '%'; end if;
  end if;
end $$;

create or replace function crm.complete_property_deal(p_tenant uuid, p_id uuid, p_date date, p_invoice boolean default true) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare d crm.property_deals; l crm.property_listings; v_left text; v_who uuid; q crm.quotes; v_inv uuid;
begin
  perform crm.require_property_manage(p_tenant);
  select * into d from crm.property_deals where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Deal not found'; end if;
  if d.status <> 'open' then raise exception 'This deal is already %', d.status; end if;
  if p_date is null or p_date > current_date + 1 then raise exception 'Choose the completion date, today or earlier'; end if;
  select string_agg(name, ', ' order by position) into v_left from crm.property_deal_steps where deal_id = d.id and required and done_at is null;
  if v_left is not null then raise exception 'Still to do before this can complete: %', v_left; end if;
  select * into l from crm.property_listings where id = d.listing_id for update;
  if coalesce(p_invoice, false) and d.commission > 0 then
    v_who := case when d.commission_from = 'owner' then l.owner_contact_id else d.buyer_contact_id end;
    if v_who is null then raise exception 'Add the owner to the listing first, so the commission has someone to be billed to'; end if;
    q.tenant_id := p_tenant; q.contact_id := v_who;
    v_inv := accounting.issue_invoice_from_lines(p_tenant, crm.customer_for_quote(q), p_date, p_date + 14, null, null, null,
      jsonb_build_array(jsonb_build_object('description', left(format('Commission on %s (ref %s)', l.title, l.number), 500), 'quantity', 1, 'unit_price', d.commission)),
      left(format('Commission: %s', l.title), 500), false);
  end if;
  update crm.property_deals set status = 'completed', completed_on = p_date, invoice_id = v_inv, updated_at = now() where id = d.id;
  update crm.property_listings set status = 'closed', updated_at = now() where id = l.id;
  update crm.property_offers set status = 'declined', updated_at = now(), history = history || jsonb_build_object('what', 'decline', 'note', 'Property sold or let to someone else', 'at', now())
    where listing_id = l.id and status in ('open', 'countered');
  -- Keep the developer's unit board in step, unless an instalment plan already looks after that unit
  if l.kind = 'sale' and l.unit_id is not null then
    update accounting.rental_units u set sale_status = 'sold', buyer_contact_id = d.buyer_contact_id, status_changed_at = now()
      from accounting.rental_properties p where u.id = l.unit_id and p.id = u.property_id and p.kind = 'project' and not exists (select 1 from accounting.sale_plans sp where sp.unit_id = u.id and sp.status <> 'cancelled');
  end if;
  return jsonb_build_object('invoice_id', v_inv);
end $$;

create or replace function crm.cancel_property_deal(p_tenant uuid, p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path to '' as $$
declare d crm.property_deals;
begin
  perform crm.require_property_manage(p_tenant);
  if btrim(coalesce(p_reason, '')) = '' then raise exception 'Say why the deal fell through'; end if;
  select * into d from crm.property_deals where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Deal not found'; end if;
  if d.status <> 'open' then raise exception 'This deal is already %', d.status; end if;
  update crm.property_deals set status = 'cancelled', cancel_reason = left(btrim(p_reason), 500), updated_at = now() where id = d.id;
  update crm.property_offers set status = 'withdrawn', updated_at = now(), history = history || jsonb_build_object('what', 'fell through', 'note', left(btrim(p_reason), 500), 'at', now()) where id = d.offer_id;
  -- Back on the market only if it is still fit to be there
  update crm.property_listings l set status = case when cardinality(crm.property_missing(l)) = 0 then 'available' else 'draft' end, updated_at = now() where l.id = d.listing_id;
end $$;

create or replace function crm.mark_property_share_paid(p_tenant uuid, p_share uuid, p_date date) returns void
language plpgsql security definer set search_path to '' as $$
begin
  perform crm.require_property_manage(p_tenant);
  if p_date is null or p_date > current_date + 1 then raise exception 'Choose a date that is not in the future'; end if;
  update crm.property_deal_shares s set paid_on = p_date from crm.property_deals d where s.id = p_share and s.tenant_id = p_tenant and d.id = s.deal_id and d.status = 'completed' and s.paid_on is null;
  if not found then raise exception 'Complete the deal first. A share can be marked paid once.'; end if;
end $$;

-- The front page of the module -------------------------------------------------------------------------------------------
create or replace function crm.property_overview(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_own uuid[] := crm.property_scope(p_tenant);
begin
  perform crm.require_property_read(p_tenant);
  return jsonb_build_object('currency', accounting.base_currency(p_tenant),
    'listings', (select jsonb_build_object('available', count(*) filter (where status = 'available'), 'private', count(*) filter (where status = 'available' and is_private), 'under_offer', count(*) filter (where status = 'under_offer'),
        'draft', count(*) filter (where status = 'draft'), 'sale_value', coalesce(sum(price) filter (where status in ('available', 'under_offer') and kind = 'sale'), 0)) from crm.property_listings where tenant_id = p_tenant),
    'commission', (select jsonb_build_object('in_progress', coalesce(sum(commission) filter (where status = 'open'), 0), 'this_year', coalesce(sum(commission) filter (where status = 'completed' and completed_on >= date_trunc('year', current_date)), 0),
        'open', count(*) filter (where status = 'open')) from crm.property_deals where tenant_id = p_tenant),
    'buyers', (select count(*) from crm.property_requirements where tenant_id = p_tenant and active),
    'enquiries', coalesce((select jsonb_agg(x) from (select e.id, c.id contact_id, c.name, coalesce(e.phone, c.phone) phone, coalesce(e.email, c.email) email, e.message, e.wants_viewing, e.created_at, l.id listing_id, l.title from crm.property_enquiries e join crm.contacts c on c.id = e.contact_id
        left join crm.property_listings l on l.id = e.listing_id where e.tenant_id = p_tenant and e.handled_at is null and (v_own is null or c.owner_id = any (v_own)) order by e.created_at desc limit 20) x), '[]'),
    'viewings', coalesce((select jsonb_agg(x) from (select v.id, v.starts_at, v.minutes, crm.property_named(c.name, c.owner_id, v_own) as name, l.id listing_id, l.title, l.photos[1] photo, crm.property_person(v.agent_id) agent from crm.property_viewings v join crm.contacts c on c.id = v.contact_id
        join crm.property_listings l on l.id = v.listing_id where v.tenant_id = p_tenant and v.status = 'booked' and v.starts_at >= now() - interval '1 hour' order by v.starts_at limit 8) x), '[]'),
    'featured', coalesce((select jsonb_agg(crm.property_card(l, v_own) order by l.price desc nulls last) from (select * from crm.property_listings where tenant_id = p_tenant and status in ('available', 'under_offer') order by price desc nulls last limit 4) l), '[]'),
    'attention', jsonb_build_object(
      'feedback', (select count(*) from crm.property_viewings where tenant_id = p_tenant and status = 'booked' and starts_at + make_interval(mins => minutes) < now()),
      'offers', (select count(*) from crm.property_offers where tenant_id = p_tenant and status in ('open', 'countered')),
      'offers_ending', (select count(*) from crm.property_offers where tenant_id = p_tenant and status in ('open', 'countered') and good_until <= current_date + 2),
      'permits', (select count(*) from crm.property_listings where tenant_id = p_tenant and status in ('available', 'under_offer') and permit_ends <= current_date + 30),
      'mandates', (select count(*) from crm.property_listings where tenant_id = p_tenant and status in ('available', 'under_offer') and mandate_ends <= current_date + 30),
      'steps', (select count(*) from crm.property_deal_steps s join crm.property_deals d on d.id = s.deal_id where s.tenant_id = p_tenant and d.status = 'open' and s.done_at is null and s.due_on < current_date)));
end $$;

create or replace function crm.set_property_enquiry_handled(p_tenant uuid, p_id uuid) returns void
language plpgsql security definer set search_path to '' as $$
begin
  perform crm.require_property_edit(p_tenant);
  perform crm.property_check_contact(p_tenant, (select contact_id from crm.property_enquiries where id = p_id and tenant_id = p_tenant), 'Enquiry not found');
  update crm.property_enquiries set handled_at = coalesce(handled_at, now()) where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Enquiry not found'; end if;
end $$;

-- Only signed-in people call these; the helpers are internal
do $$
declare f record;
begin
  for f in select p.oid::regprocedure sig, p.proname from pg_proc p where p.pronamespace = 'crm'::regnamespace and p.proname ~ 'property'
    and p.proname !~ '^property_(shown|on_site|site|collection|private)|property_(site|collection)' loop -- those belong to 9261, which sets their access itself
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname !~ '^(require_|property_(text|words|person|scope|named|check_|missing|card|match|move_contact)$|property_check_)' then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $$;
