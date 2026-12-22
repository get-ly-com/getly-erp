-- 9261 The company's property website, enquiries from it, and private collections for one client at a time.
--
--   * Website: /homes/<name>. Off until switched on. Shows public listings that are on the market and still fit to be there: a
--     listing whose permit or owner's agreement has run out disappears by itself. The exact address, the owner, the
--     private note and off-market listings are never sent to the page.
--   * An enquiry becomes a CRM contact and lead for the listing's agent, once, with limits against spam.
--   * Private collection: a link for one client with chosen homes, off-market ones included. The link is the key. Only its
--     fingerprint is stored, it runs out, and it can be switched off. The client can say yes or no to each home.
-- Needs 9260. Rollback: supabase/rollback/9261_property_website_and_private_collections_down.sql

-- The five functions visitors call are in public, like crm_quote_public and web_form_public: visitors have no way into the crm schema.
set local lock_timeout = '5s';

create table if not exists crm.property_collections (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  contact_id uuid not null references crm.contacts(id) on delete cascade,
  title text not null check (length(btrim(title)) between 1 and 120),
  message text check (length(message) <= 2000),
  link_hash text not null unique,
  expires_on date not null,
  stopped_at timestamptz,
  opens int not null default 0, last_opened_at timestamptz,
  created_by uuid, created_at timestamptz not null default now()
);
create index if not exists property_collections_tenant_idx on crm.property_collections (tenant_id, created_at desc);
create index if not exists property_collections_contact_idx on crm.property_collections (contact_id);
create table if not exists crm.property_collection_homes (
  collection_id uuid not null references crm.property_collections(id) on delete cascade,
  listing_id uuid not null references crm.property_listings(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  position int not null default 0,
  answer text check (answer in ('yes', 'no')),
  comment text check (length(comment) <= 1000), answered_at timestamptz,
  asked_at timestamptz, -- when the agent got the task to arrange a viewing
  primary key (collection_id, listing_id)
);
create index if not exists property_collection_homes_listing_idx on crm.property_collection_homes (listing_id);
create index if not exists property_collection_homes_tenant_idx on crm.property_collection_homes (tenant_id);
alter table crm.property_collections enable row level security;
alter table crm.property_collection_homes enable row level security;
revoke all on crm.property_collections, crm.property_collection_homes from public, anon, authenticated;

-- What anyone outside the company may see of a listing
create or replace function crm.property_shown(l crm.property_listings) returns jsonb
language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('id', l.id, 'number', l.number, 'title', l.title, 'kind', l.kind, 'property_type', l.property_type, 'status', l.status,
    'price', case when l.price_on_request then null else l.price end, 'price_on_request', l.price_on_request, 'rent_period', l.rent_period, 'bedrooms', l.bedrooms, 'bathrooms', l.bathrooms, 'parking', l.parking,
    'area_sqm', l.area_sqm, 'plot_sqm', l.plot_sqm, 'year_built', l.year_built, 'floor', l.floor, 'furnishing', l.furnishing, 'tenure', l.tenure, 'service_charge', l.service_charge, 'ready_on', l.ready_on,
    'area', l.area, 'city', l.city, 'country', l.country, 'headline', l.headline, 'description', l.description, 'features', to_jsonb(l.features), 'photos', to_jsonb(l.photos),
    'floor_plans', to_jsonb(l.floor_plans), 'film_url', l.film_url, 'tour_url', l.tour_url, 'permit_number', l.permit_number, 'agent', crm.property_person(l.agent_id))
$$;

create or replace function crm.property_site_company(p_tenant uuid) returns jsonb
language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('name', coalesce(s.name, t.name), 'slug', s.slug, 'strapline', s.strapline, 'intro', s.intro, 'hero_url', s.hero_url, 'email', s.email, 'phone', s.phone, 'whatsapp', s.whatsapp,
    -- Read directly: base_currency() answers USD to someone signed in to a different company
    'currency', coalesce((select x.base_currency from accounting.settings x where x.tenant_id = p_tenant), 'USD')) from public.tenants t left join crm.property_sites s on s.tenant_id = t.id where t.id = p_tenant
$$;

create or replace function crm.property_on_site(l crm.property_listings) returns boolean
language sql stable security definer set search_path to '' as $$ select l.status in ('available', 'under_offer') and not l.is_private and cardinality(crm.property_missing(l)) = 0 $$;

-- Public --------------------------------------------------------------------------------------------------------------------
create or replace function public.property_site_home(p_slug text) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare s crm.property_sites;
begin
  select * into s from crm.property_sites where slug = lower(p_slug) and enabled;
  if not found then raise exception 'This page isn’t available'; end if;
  return jsonb_build_object('company', crm.property_site_company(s.tenant_id),
    'listings', coalesce((select jsonb_agg(crm.property_shown(l) - 'description' - 'floor_plans' - 'features' || jsonb_build_object('photos', to_jsonb(l.photos[1:4])) order by l.status, case when l.price_on_request then null else l.price end desc nulls first)
      from (select * from crm.property_listings x where x.tenant_id = s.tenant_id and crm.property_on_site(x) order by x.listed_on desc nulls last limit 200) l), '[]'));
end $$;

create or replace function public.property_site_listing(p_slug text, p_number int) returns jsonb
language plpgsql volatile security definer set search_path to '' as $$
declare s crm.property_sites; l crm.property_listings;
begin
  select * into s from crm.property_sites where slug = lower(p_slug) and enabled;
  if not found then raise exception 'This page isn’t available'; end if;
  select * into l from crm.property_listings x where x.tenant_id = s.tenant_id and x.number = p_number and crm.property_on_site(x);
  if not found then raise exception 'This property is no longer on the market'; end if;
  insert into crm.property_views (listing_id, tenant_id, views) values (l.id, l.tenant_id, 1) on conflict (listing_id, day) do update set views = crm.property_views.views + 1;
  return jsonb_build_object('company', crm.property_site_company(s.tenant_id), 'listing', crm.property_shown(l),
    'similar', coalesce((select jsonb_agg(crm.property_shown(x) - 'description' - 'floor_plans' - 'features' || jsonb_build_object('photos', to_jsonb(x.photos[1:1])))
      from (select * from crm.property_listings y where y.tenant_id = s.tenant_id and y.id <> l.id and y.kind = l.kind and crm.property_on_site(y) order by (y.city is not distinct from l.city) desc, abs(case when y.price_on_request then 0 else coalesce(y.price, 0) end - case when l.price_on_request then 0 else coalesce(l.price, 0) end) limit 3) x), '[]'));
end $$;

-- A scrambled form of the visitor's address, kept for one day to stop one person flooding the form
alter table crm.property_enquiries add column if not exists visitor_hash text;

create or replace function public.property_site_enquire(p_slug text, p_number int, p_data jsonb) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare s crm.property_sites; l crm.property_listings; v_name text := left(crm.property_text(p_data, 'name'), 120); v_email text := lower(crm.property_text(p_data, 'email')); v_phone text := crm.property_text(p_data, 'phone');
  v_message text := left(crm.property_text(p_data, 'message'), 2000); v_view boolean := coalesce(p_data->>'wants_viewing', '') = 'true'; v_contact uuid; v_lead uuid; v_owner uuid;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb; v_ip text := coalesce(v_headers->>'cf-connecting-ip', v_headers->>'x-forwarded-for'); v_visitor text; v_digits text;
begin
  select * into s from crm.property_sites where slug = lower(p_slug) and enabled;
  if not found then raise exception 'This page isn’t available'; end if;
  if p_number is not null then
    select * into l from crm.property_listings x where x.tenant_id = s.tenant_id and x.number = p_number and crm.property_on_site(x);
    if not found then raise exception 'This property is no longer on the market'; end if;
  end if;
  -- A box people can't see. Only robots fill it in, and they are told it worked.
  if crm.property_text(p_data, 'website') is not null then return jsonb_build_object('ok', true); end if;
  if v_name is null then raise exception 'Enter your name'; end if;
  if v_email is null and v_phone is null then raise exception 'Enter an email or phone number so we can reply'; end if;
  if v_email is not null and (length(v_email) > 254 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$') then raise exception 'Enter a valid email'; end if;
  if v_phone is not null and v_phone !~ '^[0-9+()./ -]{5,40}$' then raise exception 'Enter a valid phone number'; end if;
  perform pg_advisory_xact_lock(hashtextextended(s.tenant_id::text, 91003));
  update crm.property_enquiries set visitor_hash = null where tenant_id = s.tenant_id and visitor_hash is not null and created_at <= now() - interval '1 day';
  if v_ip is not null then
    v_visitor := encode(sha256(convert_to(s.tenant_id::text || v_ip, 'UTF8')), 'hex');
    if (select count(*) from crm.property_enquiries where tenant_id = s.tenant_id and visitor_hash = v_visitor and created_at > now() - interval '1 day') >= 12 then raise exception 'We already have your messages and will be in touch.'; end if;
  end if;
  if (select count(*) from crm.property_enquiries where tenant_id = s.tenant_id and created_at > now() - interval '1 day') >= 300 then raise exception 'We can’t take more enquiries here today. Please call us instead.'; end if;
  perform set_config('crm.trusted', 'on', true);
  if v_email is not null then select id, owner_id into v_contact, v_owner from crm.contacts where tenant_id = s.tenant_id and lower(email) = v_email order by created_at limit 1;
  else -- phone only: the same number, however it was typed
    v_digits := regexp_replace(regexp_replace(v_phone, '[^0-9]', '', 'g'), '^00', '');
    if length(v_digits) >= 5 then select id, owner_id into v_contact, v_owner from crm.contacts where tenant_id = s.tenant_id and regexp_replace(regexp_replace(phone, '[^0-9]', '', 'g'), '^00', '') = v_digits order by created_at limit 1; end if;
  end if;
  if v_contact is not null and (select count(*) from crm.property_enquiries where contact_id = v_contact and created_at > now() - interval '1 day') >= 8 then raise exception 'We already have your messages and will be in touch.'; end if;
  if v_contact is null then
    v_owner := coalesce(l.agent_id, crm.next_owner(s.tenant_id));
    insert into crm.contacts (tenant_id, name, email, phone, owner_id, source) values (s.tenant_id, v_name, v_email, v_phone, v_owner, 'Property website') returning id into v_contact;
    insert into crm.leads (tenant_id, name, email, phone, notes, source, from_form, owner_id, status, converted_contact_id)
      values (s.tenant_id, v_name, v_email, v_phone, left(concat_ws(E'\n', case when l.id is not null then 'Asked about: ' || l.title || ' (ref ' || l.number || ')' end, v_message), 4000), 'Property website', true, v_owner, 'new', v_contact) returning id into v_lead;
  end if;
  insert into crm.property_enquiries (tenant_id, listing_id, contact_id, lead_id, message, email, phone, wants_viewing, visitor_hash) values (s.tenant_id, l.id, v_contact, v_lead, v_message, v_email, v_phone, v_view, v_visitor);
  insert into crm.activities (tenant_id, kind, subject, body, contact_id, lead_id, owner_id)
    values (s.tenant_id, 'note', left(case when v_view then 'Asked for a viewing' else 'Enquiry' end || ' from the property website' || coalesce(': ' || l.title, ''), 300), nullif(concat_ws(E'\n', v_message, 'Phone given: ' || v_phone), ''), v_contact, v_lead, coalesce(l.agent_id, v_owner));
  return jsonb_build_object('ok', true);
end $$;

create or replace function crm.property_collection_by_link(p_link text) returns crm.property_collections
language plpgsql stable security definer set search_path to '' as $$
declare c crm.property_collections;
begin
  if p_link is null or p_link !~ '^[0-9a-f]{48}$' then raise exception 'This link isn’t valid'; end if;
  select * into c from crm.property_collections where link_hash = encode(sha256(convert_to(p_link, 'UTF8')), 'hex') and stopped_at is null and expires_on >= current_date;
  if not found then raise exception 'This link has run out or was switched off'; end if;
  return c;
end $$;

create or replace function public.property_private_open(p_link text) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare c crm.property_collections := crm.property_collection_by_link(p_link);
begin
  update crm.property_collections set opens = opens + 1, last_opened_at = now() where id = c.id;
  return jsonb_build_object('company', crm.property_site_company(c.tenant_id), 'title', c.title, 'message', c.message, 'for', (select name from crm.contacts where id = c.contact_id), 'expires_on', c.expires_on,
    'from', jsonb_build_object('name', crm.property_person(c.created_by)),
    'homes', coalesce((select jsonb_agg(crm.property_shown(l) || jsonb_build_object('answer', h.answer, 'comment', h.comment) order by h.position)
      from crm.property_collection_homes h join crm.property_listings l on l.id = h.listing_id where h.collection_id = c.id and l.status in ('draft', 'available', 'under_offer')), '[]'));
end $$;

create or replace function public.property_private_answer(p_link text, p_listing uuid, p_answer text, p_comment text default null) returns void
language plpgsql security definer set search_path to '' as $$
declare c crm.property_collections := crm.property_collection_by_link(p_link); h crm.property_collection_homes; v_title text;
begin
  if p_answer is null or p_answer not in ('yes', 'no') then raise exception 'Choose yes or no'; end if;
  select * into h from crm.property_collection_homes where collection_id = c.id and listing_id = p_listing for update;
  if not found then raise exception 'That home isn’t in this collection'; end if;
  update crm.property_collection_homes set answer = p_answer, comment = nullif(left(btrim(coalesce(p_comment, '')), 1000), ''), answered_at = now() where collection_id = c.id and listing_id = p_listing;
  -- The agent gets one task the first time a client says yes to a home
  if p_answer = 'yes' and h.asked_at is null then
    update crm.property_collection_homes set asked_at = now() where collection_id = c.id and listing_id = p_listing;
    select title into v_title from crm.property_listings where id = p_listing;
    insert into crm.activities (tenant_id, kind, subject, body, due_on, contact_id, owner_id)
      values (c.tenant_id, 'task', left('Arrange a viewing: ' || v_title, 300), left('Said yes in the private collection “' || c.title || '”.', 1000), current_date + 1, c.contact_id, c.created_by);
  end if;
end $$;

-- For the team ----------------------------------------------------------------------------------------------------------------
create or replace function crm.get_property_site(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
begin
  perform crm.require_property_read(p_tenant);
  return coalesce((select to_jsonb(s) - 'tenant_id' from crm.property_sites s where s.tenant_id = p_tenant), '{"enabled": false, "require_permit": false}'::jsonb)
    || jsonb_build_object('company', (select name from public.tenants where id = p_tenant),
      'shown', (select count(*) from crm.property_listings l where l.tenant_id = p_tenant and crm.property_on_site(l)),
      'held_back', coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'title', l.title, 'why', (crm.property_missing(l))[1])) from crm.property_listings l
        where l.tenant_id = p_tenant and l.status in ('available', 'under_offer') and not l.is_private and cardinality(crm.property_missing(l)) > 0), '[]'));
end $$;

create or replace function crm.save_property_site(p_tenant uuid, p_data jsonb) returns void
language plpgsql security definer set search_path to '' as $$
declare v_slug text := lower(crm.property_text(p_data, 'slug')); v_on boolean := coalesce((crm.property_text(p_data, 'enabled'))::boolean, false); v_hero text := crm.property_text(p_data, 'hero_url');
begin
  perform crm.require_property_manage(p_tenant);
  if v_on and v_slug is null then raise exception 'Choose the web address first'; end if;
  if v_slug is not null and (v_slug !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' or v_slug = 'private') then raise exception 'The web address uses 3 to 40 small letters, numbers and dashes'; end if;
  if exists (select 1 from crm.property_sites where slug = v_slug and tenant_id <> p_tenant) then raise exception 'That web address is taken. Try another.'; end if;
  if v_hero !~ '^https://' then raise exception 'The front photo has to be a https:// link'; end if;
  if v_on and crm.property_text(p_data, 'email') is null and crm.property_text(p_data, 'phone') is null then raise exception 'Add an email or phone number so people can reach you'; end if;
  insert into crm.property_sites as s (tenant_id, slug, enabled, name, strapline, intro, hero_url, email, phone, whatsapp, require_permit)
    values (p_tenant, v_slug, v_on, crm.property_text(p_data, 'name'), crm.property_text(p_data, 'strapline'), crm.property_text(p_data, 'intro'), v_hero, crm.property_text(p_data, 'email'), crm.property_text(p_data, 'phone'),
      crm.property_text(p_data, 'whatsapp'), coalesce((crm.property_text(p_data, 'require_permit'))::boolean, false))
    on conflict (tenant_id) do update set slug = excluded.slug, enabled = excluded.enabled, name = excluded.name, strapline = excluded.strapline, intro = excluded.intro, hero_url = excluded.hero_url, email = excluded.email,
      phone = excluded.phone, whatsapp = excluded.whatsapp, require_permit = excluded.require_permit, updated_at = now();
end $$;

create or replace function crm.property_collections_overview(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_own uuid[] := crm.property_scope(p_tenant);
begin
  perform crm.require_property_read(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'title', c.title, 'name', k.name, 'contact_id', k.id, 'expires_on', c.expires_on, 'stopped', c.stopped_at is not null, 'live', c.stopped_at is null and c.expires_on >= current_date,
      'opens', c.opens, 'last_opened_at', c.last_opened_at, 'created_at', c.created_at,
      'homes', (select coalesce(jsonb_agg(jsonb_build_object('listing_id', l.id, 'title', l.title, 'photo', l.photos[1], 'is_private', l.is_private, 'answer', h.answer, 'comment', h.comment) order by h.position), '[]')
        from crm.property_collection_homes h join crm.property_listings l on l.id = h.listing_id where h.collection_id = c.id)) order by c.created_at desc)
    from (select q.* from crm.property_collections q join crm.contacts x on x.id = q.contact_id where q.tenant_id = p_tenant and (v_own is null or x.owner_id = any (v_own)) order by q.created_at desc limit 200) c join crm.contacts k on k.id = c.contact_id), '[]');
end $$;

-- Gives the link once. Only its fingerprint is kept.
create or replace function crm.create_property_collection(p_tenant uuid, p_data jsonb) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_id uuid; v_link text := encode(extensions.gen_random_bytes(24), 'hex'); v_contact uuid := (crm.property_text(p_data, 'contact_id'))::uuid; v_days int := coalesce((crm.property_text(p_data, 'days'))::int, 14); v_ids text[] := crm.property_words(p_data, 'listings', 30);
begin
  perform crm.require_property_edit(p_tenant);
  perform crm.property_check_contact(p_tenant, v_contact, 'Choose the client from your contacts');
  if cardinality(v_ids) = 0 then raise exception 'Choose at least one property'; end if;
  if v_days not between 1 and 180 then raise exception 'The link can last between 1 and 180 days'; end if;
  if (select count(distinct l.id) from crm.property_listings l where l.tenant_id = p_tenant and l.id::text = any (v_ids) and l.status in ('draft', 'available', 'under_offer')) <> (select count(distinct x) from unnest(v_ids) x) then
    raise exception 'One of those properties is sold, let or withdrawn'; end if;
  insert into crm.property_collections (tenant_id, contact_id, title, message, link_hash, expires_on, created_by)
    values (p_tenant, v_contact, coalesce(crm.property_text(p_data, 'title'), 'Selected for you'), crm.property_text(p_data, 'message'), encode(sha256(convert_to(v_link, 'UTF8')), 'hex'), current_date + v_days, auth.uid()) returning id into v_id;
  insert into crm.property_collection_homes (collection_id, listing_id, tenant_id, position) select v_id, x::uuid, p_tenant, min(n) from unnest(v_ids) with ordinality e(x, n) group by x;
  return jsonb_build_object('id', v_id, 'link', v_link);
end $$;

create or replace function crm.stop_property_collection(p_tenant uuid, p_id uuid) returns void
language plpgsql security definer set search_path to '' as $$
begin
  perform crm.require_property_edit(p_tenant);
  perform crm.property_check_contact(p_tenant, (select contact_id from crm.property_collections where id = p_id and tenant_id = p_tenant), 'Collection not found');
  update crm.property_collections set stopped_at = coalesce(stopped_at, now()) where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Collection not found'; end if;
end $$;

do $$
declare f record;
begin
  for f in select p.oid::regprocedure sig, p.proname from pg_proc p where p.pronamespace in ('crm'::regnamespace, 'public'::regnamespace)
    and p.proname in ('property_shown', 'property_site_company', 'property_on_site', 'property_site_home', 'property_site_listing', 'property_site_enquire', 'property_collection_by_link', 'property_private_open', 'property_private_answer',
      'get_property_site', 'save_property_site', 'property_collections_overview', 'create_property_collection', 'stop_property_collection') loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname in ('property_site_home', 'property_site_listing', 'property_site_enquire', 'property_private_open', 'property_private_answer') then execute format('grant execute on function %s to anon, authenticated', f.sig);
    elsif f.proname not in ('property_shown', 'property_site_company', 'property_on_site', 'property_collection_by_link') then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $$;
