-- 8990 Company links in the staff menu, customer links in the portal, and a portal that uses its saved look.
--
-- Needs 8280 (Portal > Look and welcome). 8280 only had a staff side: the portal customers open never read it.
-- Here:
--   marketing.portal_look      what a signed-in portal person should see: colour, logo, text size, menu, welcome, links
--   crm.cp_settings_*          the menu must name real portal tabs, and the standard welcome is the one kept in
--                              marketing.portal_settings (Marketing > Customer portal), so there is one welcome, not two
--   crm.cp_member, cp_ rules   follow the company's sign-in rules (8760/8761 came after 8280 was written)
--   core.company_links         one table for both kinds of link; place = 'staff' or 'customer'
--
-- Who sees a staff link: everyone when no role or person is chosen; otherwise those roles and people. Owners and admins
-- always see every link. Hiding a link only tidies the menu; it never opens or closes the page behind it.
-- A deleted role, person or group leaves its id behind on purpose: the link then shows to fewer people, never to more.
-- Addresses: https, or for staff a page under /dashboard. Undo: supabase/rollback/8990_company_links_down.sql

create table if not exists core.company_links (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  place text not null check (place in ('staff', 'customer')),
  name text not null check (length(btrim(name)) between 1 and 40),
  url text not null check (length(url) <= 1000),
  icon text not null default 'external' check (icon ~ '^[a-z-]{1,30}$'),
  new_tab boolean not null default true,
  active boolean not null default true,
  position int not null default 0,
  role_ids uuid[] not null default '{}',
  user_ids uuid[] not null default '{}',
  group_ids uuid[] not null default '{}',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  updated_by uuid
);
create index if not exists company_links_tenant on core.company_links (tenant_id, place, position);
alter table core.company_links enable row level security;
-- Read and written only through the functions below
revoke all on core.company_links from public, anon, authenticated;
drop trigger if exists company_links_audit on core.company_links;
create trigger company_links_audit after insert or update or delete on core.company_links
  for each row execute function accounting.audit_row('id');

-- Kept in step with checkLinkUrl in frontend/lib/companyLinks.ts
create or replace function core.link_url_ok(p_place text, p_url text)
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(
    -- https://host.tld[:port][/path]; no user name or password in front of the host, no spaces, quotes or backslashes
    p_url ~* '^https://([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*[a-z0-9](:[0-9]{1,5})?([/?#][^[:space:]"''<>\\`]*)?$'
    or (p_place = 'staff' and p_url ~ '^/dashboard(/[A-Za-z0-9_-]+)*/?(\?[A-Za-z0-9_=&%.+-]*)?$'), false)
$$;

create or replace function core.links_role(p_tenant uuid)
returns text language sql stable security definer set search_path to '' as $$
  select m.role from public.tenant_members m
   where m.tenant_id = p_tenant and m.user_id = (select auth.uid()) and access.signin_ok(m.tenant_id)
$$;

create or replace function core.links_manager(p_tenant uuid)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if coalesce(core.links_role(p_tenant), '') not in ('owner', 'admin') then
    raise exception 'Only owners and admins can change links';
  end if;
end $$;

-- The links this person sees in their menu
create or replace function public.company_links_mine(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text := core.links_role(p_tenant); v_roles uuid[];
begin
  if v_role is null then raise exception 'Not found'; end if;
  v_roles := array(select mr.role_id from access.member_roles mr
                    where mr.tenant_id = p_tenant and mr.user_id = (select auth.uid()) and (mr.valid_until is null or mr.valid_until > now()));
  return coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'name', l.name, 'url', l.url, 'icon', l.icon, 'new_tab', l.new_tab)
                                    order by l.position, l.created_at)
    from core.company_links l
   where l.tenant_id = p_tenant and l.place = 'staff' and l.active
     and (v_role in ('owner', 'admin') or (l.role_ids = '{}' and l.user_ids = '{}')
          or l.role_ids && v_roles or (select auth.uid()) = any (l.user_ids))), '[]'::jsonb);
end $$;

-- For the setup screens: every link, and who it can be shown to
create or replace function public.company_links_list(p_tenant uuid, p_place text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform core.links_manager(p_tenant);
  return jsonb_build_object(
    'links', coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'name', l.name, 'url', l.url, 'icon', l.icon, 'new_tab', l.new_tab,
        'active', l.active, 'role_ids', l.role_ids, 'user_ids', l.user_ids, 'group_ids', l.group_ids) order by l.position, l.created_at)
      from core.company_links l where l.tenant_id = p_tenant and l.place = p_place), '[]'::jsonb),
    'roles', case when p_place = 'staff' then coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name) order by r.name)
      from access.roles r where r.tenant_id = p_tenant), '[]'::jsonb) else '[]'::jsonb end,
    'people', case when p_place = 'staff' then coalesce((select jsonb_agg(jsonb_build_object('id', m.user_id,
        'name', coalesce(nullif(u.raw_user_meta_data ->> 'full_name', ''), nullif(u.raw_user_meta_data ->> 'name', ''), u.email)) order by u.email)
      from public.tenant_members m join auth.users u on u.id = m.user_id
     where m.tenant_id = p_tenant and m.role not in ('owner', 'admin')), '[]'::jsonb) else '[]'::jsonb end,
    'groups', case when p_place = 'customer' then coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name) order by g.name)
      from revenue.customer_groups g where g.tenant_id = p_tenant), '[]'::jsonb) else '[]'::jsonb end);
end $$;

create or replace function core.link_ids(p jsonb)
returns uuid[] language sql immutable set search_path to '' as $$
  select coalesce(array_agg(distinct x::uuid), '{}') from jsonb_array_elements_text(case when jsonb_typeof(p) = 'array' then p else '[]'::jsonb end) x
$$;

create or replace function public.company_link_save(p_tenant uuid, p_place text, p_id uuid, p_link jsonb)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare
  v_id uuid; v_name text := btrim(coalesce(p_link ->> 'name', '')); v_url text := btrim(coalesce(p_link ->> 'url', ''));
  v_roles uuid[]; v_people uuid[]; v_groups uuid[]; v_old core.company_links;
begin
  perform core.links_manager(p_tenant);
  if p_place is null or p_place not in ('staff', 'customer') then raise exception 'Links go in the staff menu or the customer portal'; end if;
  if length(v_name) not between 1 and 40 then raise exception 'Give the link a name of up to 40 characters'; end if;
  if length(v_url) > 1000 then raise exception 'That address is too long'; end if;
  if not core.link_url_ok(p_place, v_url) then
    raise exception '%', case when p_place = 'staff' then 'Use a full address starting with https://, or an ErpJoy page starting with /dashboard'
                              else 'Use a full address starting with https://' end;
  end if;
  if p_id is not null then
    select * into v_old from core.company_links where id = p_id and tenant_id = p_tenant and place = p_place for update;
    if not found then raise exception 'That link has been deleted'; end if;
  end if;
  v_roles := case when p_place = 'staff' then core.link_ids(p_link -> 'role_ids') else '{}' end;
  v_people := case when p_place = 'staff' then core.link_ids(p_link -> 'user_ids') else '{}' end;
  v_groups := case when p_place = 'customer' then core.link_ids(p_link -> 'group_ids') else '{}' end;
  -- Only this company's own roles, people and groups; ids already on the link may point at something since deleted
  if exists (select 1 from unnest(v_roles) x where x <> all (coalesce(v_old.role_ids, '{}')) and not exists (select 1 from access.roles r where r.id = x and r.tenant_id = p_tenant))
     or exists (select 1 from unnest(v_people) x where x <> all (coalesce(v_old.user_ids, '{}')) and not exists (select 1 from public.tenant_members m where m.user_id = x and m.tenant_id = p_tenant))
     or exists (select 1 from unnest(v_groups) x where x <> all (coalesce(v_old.group_ids, '{}')) and not exists (select 1 from revenue.customer_groups g where g.id = x and g.tenant_id = p_tenant)) then
    raise exception 'Someone you chose is no longer here. Reload the page and choose again';
  end if;

  if p_id is null then
    -- one at a time per company, so two people adding at once can't pass the limit
    perform pg_advisory_xact_lock(hashtextextended('company_links:' || p_tenant::text, 0));
    if (select count(*) from core.company_links where tenant_id = p_tenant and place = p_place) >= 30 then
      raise exception 'You can have up to 30 links. Delete one first';
    end if;
    insert into core.company_links (tenant_id, place, name, url, icon, new_tab, active, position, role_ids, user_ids, group_ids, updated_by)
    values (p_tenant, p_place, v_name, v_url, coalesce(p_link ->> 'icon', 'external'), coalesce((p_link ->> 'new_tab')::boolean, true),
            coalesce((p_link ->> 'active')::boolean, true),
            (select coalesce(max(position), 0) + 1 from core.company_links where tenant_id = p_tenant and place = p_place),
            v_roles, v_people, v_groups, (select auth.uid()))
    returning id into v_id;
    return v_id;
  end if;
  update core.company_links set name = v_name, url = v_url, icon = coalesce(p_link ->> 'icon', icon),
         new_tab = coalesce((p_link ->> 'new_tab')::boolean, new_tab), active = coalesce((p_link ->> 'active')::boolean, active),
         role_ids = v_roles, user_ids = v_people, group_ids = v_groups, updated_at = now(), updated_by = (select auth.uid())
   where id = p_id;
  return p_id;
end $$;

create or replace function public.company_link_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform core.links_manager(p_tenant);
  delete from core.company_links where id = p_id and tenant_id = p_tenant;
end $$;

-- p_ids: the links in their new order; any left out keep their place after these
create or replace function public.company_links_order(p_tenant uuid, p_place text, p_ids uuid[])
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform core.links_manager(p_tenant);
  update core.company_links l set position = n.pos
    from (select id, row_number() over (order by array_position(p_ids, id) nulls last, position, created_at) pos
            from core.company_links where tenant_id = p_tenant and place = p_place) n
   where l.id = n.id and l.position <> n.pos;
end $$;

-- Portal settings (8280) ---------------------------------------------------------------------------------------------------

create or replace function crm.cp_member(p_tenant uuid, p_admin boolean default false)
returns void language plpgsql stable security definer set search_path to '' as $$
declare v_role text := core.links_role(p_tenant);
begin
  if v_role is null or (p_admin and v_role not in ('owner', 'admin')) then
    raise exception '%', case when p_admin then 'Only owners and admins can change the portal' else 'Not allowed' end using errcode = '42501';
  end if;
end $$;

do $$
declare t text;
begin
  foreach t in array array['cp_articles', 'cp_questions', 'cp_answers', 'cp_settings', 'cp_welcome_rules', 'cp_feedback', 'cp_events'] loop
    execute format('alter policy %I on crm.%I using (exists (select 1 from public.tenant_members m where m.tenant_id = %I.tenant_id '
      || 'and m.user_id = (select auth.uid()) and access.signin_ok(m.tenant_id)))', t || '_read', t, t);
  end loop;
end $$;

-- The tabs a customer can have, besides Overview, which always comes first
create or replace function crm.cp_tabs()
returns text[] language sql immutable set search_path to '' as $$
  select array['Quotes', 'Orders', 'Bookings', 'Invoices', 'Statement', 'Payments', 'Help']
$$;
alter table crm.cp_settings alter column menu set default array['Quotes', 'Orders', 'Bookings', 'Invoices', 'Statement', 'Payments', 'Help'];

create or replace function crm.cp_settings_get(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s crm.cp_settings; v_saved boolean;
begin
  perform crm.cp_member(p_tenant);
  select * into s from crm.cp_settings where tenant_id = p_tenant;
  v_saved := found;
  if not v_saved then
    s.brand_color := '#2563eb'; s.menu := crm.cp_tabs(); s.show_kb := true; s.show_community := true;
    s.show_feedback := true; s.phone_layout := true; s.big_buttons := true; s.font_px := 14;
  end if;
  return to_jsonb(s) - 'tenant_id' - 'updated_by'
    || jsonb_build_object('saved', v_saved, 'welcome', coalesce((select welcome from marketing.portal_settings where tenant_id = p_tenant), ''));
end $$;

create or replace function crm.cp_settings_save(p_tenant uuid, p jsonb)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare v_menu text[]; v_logo text := nullif(btrim(coalesce(p ->> 'logo_url', '')), ''); v_welcome text := nullif(btrim(coalesce(p ->> 'welcome', '')), '');
begin
  perform crm.cp_member(p_tenant, true);
  if jsonb_typeof(p -> 'menu') is distinct from 'array' then raise exception 'Choose the menu tabs'; end if;
  v_menu := array(select x from jsonb_array_elements_text(p -> 'menu') with ordinality e(x, n) where x = any (crm.cp_tabs()) group by x order by min(n));
  if cardinality(v_menu) <> jsonb_array_length(p -> 'menu') then raise exception 'The menu has a tab the portal doesn''t have. Reload the page and choose again'; end if;
  if coalesce(p ->> 'brand_color', '') !~ '^#[0-9a-fA-F]{6}$' then raise exception 'Choose a main colour'; end if;
  if v_logo is not null and (length(v_logo) > 500 or not core.link_url_ok('customer', v_logo)) then raise exception 'The logo needs a full address starting with https://'; end if;
  if length(v_welcome) > 500 then raise exception 'Keep the welcome under 500 characters'; end if;
  if coalesce((p ->> 'font_px')::int, 14) not between 12 and 24 then raise exception 'Text size goes from 12 to 24'; end if;

  insert into crm.cp_settings as s (tenant_id, brand_color, logo_url, menu, big_buttons, font_px, updated_by, updated_at)
  values (p_tenant, p ->> 'brand_color', v_logo, v_menu, coalesce((p ->> 'big_buttons')::boolean, true), coalesce((p ->> 'font_px')::int, 14), (select auth.uid()), now())
  on conflict (tenant_id) do update set brand_color = excluded.brand_color, logo_url = excluded.logo_url, menu = excluded.menu,
    big_buttons = excluded.big_buttons, font_px = excluded.font_px, updated_by = excluded.updated_by, updated_at = now();

  perform marketing.portal_settings_row(p_tenant);
  -- Left alone unless it was sent, so saving a colour never undoes a welcome someone else just changed
  if p ? 'welcome' then
    update marketing.portal_settings set welcome = v_welcome, updated_at = now() where tenant_id = p_tenant and welcome is distinct from v_welcome;
  end if;
end $$;

-- The phone part of the portal score: only what the portal really does. Its menu scrolls sideways, and it always fits a phone.
create or replace function crm.cp_phone_checks(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s jsonb := crm.cp_settings_get(p_tenant);
begin
  return jsonb_build_array(
    jsonb_build_object('check', 'Big, thumb-sized buttons', 'ok', (s ->> 'big_buttons')::boolean, 'why', 'Small buttons are hard to hit with a thumb.'),
    jsonb_build_object('check', 'Text of 14px or more', 'ok', (s ->> 'font_px')::int >= 14, 'why', 'Text is ' || (s ->> 'font_px') || 'px; under 14px is hard to read.'));
end $$;

-- The score had five checks written into it; now it counts the ones there are
do $do$
declare d text := pg_get_functiondef('crm.cp_report'::regproc);
begin
  d := replace(replace(d, $x$'got', v_ok * 4,$x$, $x$'got', round(20.0 * v_ok / jsonb_array_length(v_checks)),$x$), $x$' of 5 phone checks pass.'$x$, $x$' of ' || jsonb_array_length(v_checks) || ' phone checks pass.'$x$);
  if position($x$'got', round(20.0 * v_ok / jsonb_array_length(v_checks)),$x$ in d) = 0 or position($x$' of ' || jsonb_array_length(v_checks) || ' phone checks pass.'$x$ in d) = 0 then raise exception 'crm.cp_report is not the version this expects'; end if;
  execute d;
end $do$;

-- What the portal shows the person signed in to it. brand_color and menu are null until the company saves a look, and the
-- portal then keeps its standard look. The menu, welcome rules and links are for customers; suppliers get the look only.
create or replace function marketing.portal_look(p_session text)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare me record; s crm.cp_settings; v_welcome text; v_groups uuid[]; v_new boolean; v_owes boolean;
begin
  select * into me from marketing.portal_who(p_session);
  select * into s from crm.cp_settings where tenant_id = me.w_tenant;
  if me.w_kind = 'customer' then
    v_groups := array(select gm.group_id from revenue.customer_group_members gm where gm.tenant_id = me.w_tenant and gm.customer_id = me.w_customer);
    v_new := exists (select 1 from accounting.customers c where c.id = me.w_customer and c.tenant_id = me.w_tenant and c.created_at > now() - interval '30 days');
    v_owes := coalesce((select sum(i.amount - i.amount_paid - i.amount_credited) from accounting.invoices i
      where i.tenant_id = me.w_tenant and i.customer_id = me.w_customer and i.status in ('sent', 'partial')), 0) > 0;
    -- Same order and tests as crm.cp_welcome_preview
    select w.message into v_welcome from crm.cp_welcome_rules w
     where w.tenant_id = me.w_tenant and w.active
       and case w.match_kind when 'everyone' then true
             when 'group' then exists (select 1 from revenue.customer_groups g where g.id = any (v_groups) and lower(g.name) = lower(btrim(w.match_value)))
             when 'new_customer' then v_new
             when 'owes_money' then v_owes end
     order by w.priority, w.name limit 1;
  end if;
  return jsonb_build_object('brand_color', s.brand_color, 'logo_url', s.logo_url, 'font_px', s.font_px, 'big_buttons', s.big_buttons,
    'menu', case when me.w_kind = 'customer' then to_jsonb(s.menu) end,
    'welcome', v_welcome,
    'links', case when me.w_kind = 'customer' then coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'name', l.name, 'url', l.url, 'icon', l.icon, 'new_tab', l.new_tab)
        order by l.position, l.created_at)
      from core.company_links l where l.tenant_id = me.w_tenant and l.place = 'customer' and l.active and (l.group_ids = '{}' or l.group_ids && v_groups)), '[]'::jsonb)
      else '[]'::jsonb end);
end $$;

revoke all on function core.link_url_ok(text, text), core.links_role(uuid), core.links_manager(uuid), core.link_ids(jsonb), crm.cp_tabs(),
  public.company_links_mine(uuid), public.company_links_list(uuid, text), public.company_link_save(uuid, text, uuid, jsonb),
  public.company_link_delete(uuid, uuid), public.company_links_order(uuid, text, uuid[]), marketing.portal_look(text),
  crm.cp_member(uuid, boolean), crm.cp_settings_get(uuid), crm.cp_settings_save(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.company_links_mine(uuid), public.company_links_list(uuid, text), public.company_link_save(uuid, text, uuid, jsonb),
  public.company_link_delete(uuid, uuid), public.company_links_order(uuid, text, uuid[]),
  crm.cp_settings_get(uuid), crm.cp_settings_save(uuid, jsonb) to authenticated;
-- Asked by our own server with the portal session, which it checks itself, like the other portal_ functions
grant execute on function marketing.portal_look(text) to anon, authenticated;
