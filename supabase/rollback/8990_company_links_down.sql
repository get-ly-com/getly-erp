-- Rollback 8990. Run before 8280's rollback. Links are lost; portal looks saved since stay in crm.cp_settings.
drop function if exists marketing.portal_look(text), public.company_links_mine(uuid), public.company_links_list(uuid, text),
  public.company_link_save(uuid, text, uuid, jsonb), public.company_link_delete(uuid, uuid), public.company_links_order(uuid, text, uuid[]);
drop table if exists core.company_links;
-- Back to 8280's own versions
create or replace function crm.cp_member(p_tenant uuid, p_admin boolean default false)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = (select auth.uid())
                  and (not p_admin or m.role in ('owner', 'admin'))) then
    raise exception '%', case when p_admin then 'Only owners and admins can change the portal' else 'Not allowed' end
      using errcode = '42501';
  end if;
end $$;

create or replace function crm.cp_settings_get(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s crm.cp_settings;
begin
  perform crm.cp_member(p_tenant);
  select * into s from crm.cp_settings where tenant_id = p_tenant;
  if not found then s.tenant_id := p_tenant; s.brand_color := '#2563eb'; s.welcome := 'Welcome to your account';
    s.menu := array['Orders', 'Invoices', 'Help', 'Questions', 'Feedback']; s.show_kb := true; s.show_community := true;
    s.show_feedback := true; s.phone_layout := true; s.big_buttons := true; s.font_px := 16; end if;
  return to_jsonb(s) - 'tenant_id' - 'updated_by';
end $$;

create or replace function crm.cp_settings_save(p_tenant uuid, p jsonb)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant, true);
  if jsonb_typeof(p->'menu') is distinct from 'array' or jsonb_array_length(p->'menu') > 12 then
    raise exception 'Menu must be a list of up to 12 items' using errcode = '22023';
  end if;
  insert into crm.cp_settings as s (tenant_id, brand_color, logo_url, logo_kb, welcome, menu, show_kb, show_community,
                                    show_feedback, phone_layout, big_buttons, font_px, updated_by, updated_at)
  values (p_tenant, coalesce(p->>'brand_color', '#2563eb'), nullif(btrim(p->>'logo_url'), ''), (p->>'logo_kb')::int,
          coalesce(p->>'welcome', ''), array(select left(btrim(x), 40) from jsonb_array_elements_text(p->'menu') x where btrim(x) <> ''),
          coalesce((p->>'show_kb')::boolean, true), coalesce((p->>'show_community')::boolean, true),
          coalesce((p->>'show_feedback')::boolean, true), coalesce((p->>'phone_layout')::boolean, true),
          coalesce((p->>'big_buttons')::boolean, true), coalesce((p->>'font_px')::int, 16), (select auth.uid()), now())
  on conflict (tenant_id) do update set brand_color = excluded.brand_color, logo_url = excluded.logo_url,
    logo_kb = excluded.logo_kb, welcome = excluded.welcome, menu = excluded.menu, show_kb = excluded.show_kb,
    show_community = excluded.show_community, show_feedback = excluded.show_feedback, phone_layout = excluded.phone_layout,
    big_buttons = excluded.big_buttons, font_px = excluded.font_px, updated_by = excluded.updated_by, updated_at = now();
end $$;
create or replace function crm.cp_phone_checks(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s jsonb := crm.cp_settings_get(p_tenant);
begin
  return jsonb_build_array(
    jsonb_build_object('check', 'Phone layout switched on', 'ok', (s->>'phone_layout')::boolean,
      'why', 'Without it, customers on phones see the desktop page and have to pinch and zoom.'),
    jsonb_build_object('check', 'Big tap targets', 'ok', (s->>'big_buttons')::boolean,
      'why', 'Buttons at least 44px tall are easy to hit with a thumb.'),
    jsonb_build_object('check', 'Short menu (6 items or fewer)', 'ok', jsonb_array_length(s->'menu') <= 6,
      'why', 'Menu has ' || jsonb_array_length(s->'menu') || ' items; more than 6 does not fit on a phone screen.'),
    jsonb_build_object('check', 'Readable text (15px or more)', 'ok', (s->>'font_px')::int >= 15,
      'why', 'Text is ' || (s->>'font_px') || 'px; below 15px is hard to read on a phone.'),
    jsonb_build_object('check', 'Light logo (under 200 KB)', 'ok', coalesce((s->>'logo_kb')::int, 0) < 200,
      'why', 'A heavy logo slows the page on mobile data. Size given: ' || coalesce(s->>'logo_kb', 'none') || ' KB.'));
end $$;

-- The score counts five checks again
do $do$
declare d text := pg_get_functiondef('crm.cp_report'::regproc);
begin
  d := replace(replace(d, $x$'got', round(20.0 * v_ok / jsonb_array_length(v_checks)),$x$, $x$'got', v_ok * 4,$x$), $x$' of ' || jsonb_array_length(v_checks) || ' phone checks pass.'$x$, $x$' of 5 phone checks pass.'$x$);
  if position($x$'got', v_ok * 4,$x$ in d) = 0 or position($x$' of 5 phone checks pass.'$x$ in d) = 0 then raise exception 'crm.cp_report is not the version this expects'; end if;
  execute d;
end $do$;

alter table crm.cp_settings alter column menu set default array['Orders', 'Invoices', 'Help', 'Questions', 'Feedback'];
drop function if exists crm.cp_tabs(), core.links_manager(uuid), core.links_role(uuid), core.link_ids(jsonb), core.link_url_ok(text, text);
-- The cp_ table rules keep the sign-in check: it is the stricter version.
