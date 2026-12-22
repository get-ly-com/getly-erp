\set QUIET on
-- ids: a = company, 1x = people, 2x = roles, 3x = groups, 4x = customers
create function t.i(n int) returns uuid language sql immutable as $$ select ('00000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;
create function t.me(n int) returns void language sql as $$ select set_config('t.uid', t.i(n)::text, false) $$;
create function t.ok(p_what text, p boolean) returns void language plpgsql as $$ begin if p is not true then raise exception 'FAIL %', p_what; end if; end $$;
create function t.no(p_what text, p_sql text, p_like text) returns void language plpgsql as $$ declare m text; begin
  begin execute p_sql; exception when others then m := sqlerrm; end;
  if m is null or m not like p_like then raise exception 'FAIL %: got %', p_what, coalesce(m, 'no refusal'); end if; end $$;
create function t.names(j jsonb) returns text language sql as $$ select coalesce(string_agg(x ->> 'name', ',' order by n), '') from jsonb_array_elements(j) with ordinality e(x, n) $$;
insert into public.tenants values (t.i(1), 'A'), (t.i(2), 'B');
insert into auth.users (id, email) select t.i(n), 'u' || n || '@x.test' from generate_series(10, 14) n;
insert into public.tenant_members values (t.i(1), t.i(10), 'owner'), (t.i(1), t.i(11), 'member'), (t.i(1), t.i(12), 'member'), (t.i(1), t.i(13), 'viewer'), (t.i(2), t.i(14), 'owner');
insert into access.roles values (t.i(20), t.i(1), 'Sales'), (t.i(21), t.i(1), 'Old'), (t.i(22), t.i(2), 'Other company');
insert into access.member_roles values (t.i(1), t.i(11), t.i(20), null), (t.i(1), t.i(12), t.i(20), now() - interval '1 day');
insert into revenue.customer_groups values (t.i(30), t.i(1), 'Trade'), (t.i(31), t.i(2), 'Theirs');
insert into accounting.customers values (t.i(40), t.i(1), 'Trade co', now() - interval '1 year'), (t.i(41), t.i(1), 'New co', now()), (t.i(42), t.i(1), 'Old co', now() - interval '1 year');
insert into revenue.customer_group_members values (t.i(40), t.i(1), t.i(30));
insert into accounting.invoices values (t.i(1), t.i(42), 100, 0, 0, 'sent'), (t.i(1), t.i(40), 100, 100, 0, 'paid');
insert into marketing.portal_users values ('trade', t.i(1), 'customer', t.i(40)), ('new', t.i(1), 'customer', t.i(41)), ('old', t.i(1), 'customer', t.i(42)), ('sup', t.i(1), 'supplier', null), ('b', t.i(2), 'customer', null);
grant all on all functions in schema t to anon, authenticated;

-- Addresses
select t.ok('good ' || u, core.link_url_ok('staff', u)) from unnest(array['https://bank.example.com', 'https://a.co.uk/x?y=1#z', 'https://x.io:8443/', '/dashboard', '/dashboard/crm/leads?tab=mine', 'https://xn--mgbaam7a8h.xn--mgbaam7a']) u;
select t.ok('bad ' || coalesce(u, 'null'), not core.link_url_ok('staff', u)) from unnest(array[null, '', 'http://bank.example.com', 'javascript:alert(1)', 'JaVaScRiPt:alert(1)', 'data:text/html,x', '//evil.test',
  '/\evil.test', '/dashboard/../x', '/dashboard//evil.test', '/dashboard.evil.test', '/portal', 'https://erpjoy.com@evil.test/', 'https://a b.com', 'https://x.com/"onclick=', 'https://localhost', 'https://10.0.0.1/',
  E'https://x.com/\nx', E'/dashboard\n', E'https://x.com\n', 'https:///x.com', 'https://x.com\@evil.test']) u;
select t.ok('customers get no app pages', not core.link_url_ok('customer', '/dashboard'));

set role authenticated;
select t.me(10);
create temp table l as select 'all' k, company_link_save(t.i(1), 'staff', null, '{"name":"All","url":"https://all.example.com"}') id;
insert into l select 'sales', company_link_save(t.i(1), 'staff', null, jsonb_build_object('name', 'Sales', 'url', '/dashboard/crm', 'role_ids', jsonb_build_array(t.i(20))));
insert into l select 'one', company_link_save(t.i(1), 'staff', null, jsonb_build_object('name', 'One', 'url', 'https://one.example.com', 'user_ids', jsonb_build_array(t.i(13))));
insert into l select 'off', company_link_save(t.i(1), 'staff', null, '{"name":"Off","url":"https://off.example.com","active":false}');
insert into l select 'cust', company_link_save(t.i(1), 'customer', null, '{"name":"For all","url":"https://c.example.com"}');
insert into l select 'trade', company_link_save(t.i(1), 'customer', null, jsonb_build_object('name', 'Trade only', 'url', 'https://t.example.com', 'group_ids', jsonb_build_array(t.i(30))));
select t.ok('owner sees every switched-on staff link', t.names(company_links_mine(t.i(1))) = 'All,Sales,One');
select t.me(11), t.ok('role', t.names(company_links_mine(t.i(1))) = 'All,Sales');
select t.me(12), t.ok('role that ran out', t.names(company_links_mine(t.i(1))) = 'All');
select t.me(13), t.ok('person', t.names(company_links_mine(t.i(1))) = 'All,One');
select t.no('member lists', format('select company_links_list(%L, ''staff'')', t.i(1)), 'Only owners%');
select t.no('member adds', format('select company_link_save(%L, ''staff'', null, ''{"name":"x","url":"https://x.com"}'')', t.i(1)), 'Only owners%');
select t.no('member deletes', format('select company_link_delete(%L, %L)', t.i(1), (select id from l where k = 'all')), 'Only owners%');
select t.no('member reorders', format('select company_links_order(%L, ''staff'', ''{}'')', t.i(1)), 'Only owners%');
select t.no('member portal look', format('select crm.cp_settings_save(%L, ''{}'')', t.i(1)), 'Only owners%');
select t.no('table closed', 'select * from core.company_links', '%permission denied%');

-- Another company
select t.me(14);
select t.no('other company reads', format('select company_links_mine(%L)', t.i(1)), 'Not found');
select t.no('other company edits by id', format('select company_link_save(%L, ''staff'', %L, ''{"name":"x","url":"https://x.com"}'')', t.i(2), (select id from l where k = 'all')), '%deleted%');
select company_link_delete(t.i(2), (select id from l where k = 'all'));
select t.no('other company''s role', format('select company_link_save(%L, ''staff'', null, %L)', t.i(2), jsonb_build_object('name', 'x', 'url', 'https://x.com', 'role_ids', jsonb_build_array(t.i(20)))), 'Someone you chose%');

select t.me(10);
select t.ok('still there', t.names(company_links_mine(t.i(1))) = 'All,Sales,One');
select t.no('other company''s group', format('select company_link_save(%L, ''customer'', null, %L)', t.i(1), jsonb_build_object('name', 'x', 'url', 'https://x.com', 'group_ids', jsonb_build_array(t.i(31)))), 'Someone you chose%');
select t.no('bad address', format('select company_link_save(%L, ''staff'', null, ''{"name":"x","url":"javascript:alert(1)"}'')', t.i(1)), 'Use a full%');
select t.no('no name', format('select company_link_save(%L, ''staff'', null, ''{"name":" ","url":"https://x.com"}'')', t.i(1)), 'Give the link%');
select company_links_order(t.i(1), 'staff', array[(select id from l where k = 'one'), (select id from l where k = 'all')]);
select t.ok('order', t.names(company_links_mine(t.i(1))) = 'One,All,Sales');
select t.ok('lists', jsonb_array_length(company_links_list(t.i(1), 'staff') -> 'people') = 3 and t.names(company_links_list(t.i(1), 'staff') -> 'roles') = 'Old,Sales' and t.names(company_links_list(t.i(1), 'customer') -> 'groups') = 'Trade');
select set_config('t.signin', 'off', false);
select t.no('sign-in rules hold: links', format('select company_links_mine(%L)', t.i(1)), 'Not found');
select t.no('sign-in rules hold: look', format('select crm.cp_settings_get(%L)', t.i(1)), 'Not allowed');
select set_config('t.signin', '', false);

-- A deleted role never widens who sees the link, and the link can still be edited
reset role; delete from access.roles where id = t.i(20); delete from access.member_roles where role_id = t.i(20); set role authenticated;
select t.me(11), t.ok('deleted role', t.names(company_links_mine(t.i(1))) = 'All');
select t.me(10), company_link_save(t.i(1), 'staff', (select id from l where k = 'sales'), jsonb_build_object('name', 'Sales 2', 'url', '/dashboard/crm', 'role_ids', jsonb_build_array(t.i(20))));

-- Portal, before a look is saved
set role anon;
select t.ok('no look yet', (j ->> 'brand_color') is null and (j ->> 'menu') is null and (j ->> 'welcome') is null and t.names(j -> 'links') = 'For all,Trade only') from marketing.portal_look('trade') j;
select t.ok('group link hidden', t.names(marketing.portal_look('old') -> 'links') = 'For all');
select t.ok('supplier', marketing.portal_look('sup') -> 'links' = '[]');
select t.ok('other company portal', marketing.portal_look('b') -> 'links' = '[]');
select t.no('no session', $$select marketing.portal_look('nope')$$, 'Please sign in%');
select t.no('anon links', format('select company_links_mine(%L)', t.i(1)), '%permission denied%');

set role authenticated;
select t.me(10), t.ok('defaults', (crm.cp_settings_get(t.i(1)) ->> 'saved') = 'false' and jsonb_array_length(crm.cp_settings_get(t.i(1)) -> 'menu') = 7);
select crm.cp_settings_save(t.i(1), '{"brand_color":"#aa0000","logo_url":"https://x.example.com/l.png","menu":["Invoices","Help"],"welcome":" Hello there ","font_px":16,"big_buttons":true}');
select crm.cp_settings_save(t.i(1), '{"brand_color":"#aa0000","logo_url":"https://x.example.com/l.png","menu":["Invoices","Help"],"font_px":16,"big_buttons":true}');
select t.ok('welcome kept when not sent', (crm.cp_settings_get(t.i(1)) ->> 'welcome') = 'Hello there');
select t.no('made-up tab', format('select crm.cp_settings_save(%L, ''{"brand_color":"#aa0000","menu":["Questions"]}'')', t.i(1)), 'The menu has a tab%');
select t.no('tab twice', format('select crm.cp_settings_save(%L, ''{"brand_color":"#aa0000","menu":["Help","Help"]}'')', t.i(1)), 'The menu has a tab%');
select t.no('bad colour', format('select crm.cp_settings_save(%L, ''{"brand_color":"red;x","menu":[]}'')', t.i(1)), 'Choose a main colour');
select t.no('bad logo', format('select crm.cp_settings_save(%L, ''{"brand_color":"#aa0000","menu":[],"logo_url":"http://x.com/a"}'')', t.i(1)), 'The logo needs%');
select t.ok('one welcome', (crm.cp_settings_get(t.i(1)) ->> 'welcome') = 'Hello there');
select crm.cp_rule_save(t.i(1), null, 'Trade', 'group', 'trade', 'Hello trade', null, 10, true), crm.cp_rule_save(t.i(1), null, 'New', 'new_customer', null, 'Hello new', null, 20, true),
  crm.cp_rule_save(t.i(1), null, 'Owes', 'owes_money', null, 'Please pay', null, 30, true), crm.cp_rule_save(t.i(1), null, 'Switched off', 'everyone', null, 'Never', null, 1, false);
select t.ok('report still works', (crm.cp_report(t.i(1)) ->> 'score') is not null);
set role anon;
select t.ok('saved look', j ->> 'brand_color' = '#aa0000' and j -> 'menu' = '["Invoices","Help"]' and j ->> 'welcome' = 'Hello trade') from marketing.portal_look('trade') j;
select t.ok('new customer', marketing.portal_look('new') ->> 'welcome' = 'Hello new');
select t.ok('owes money', marketing.portal_look('old') ->> 'welcome' = 'Please pay');
select t.ok('supplier: look, no menu or rule', j ->> 'brand_color' = '#aa0000' and (j ->> 'menu') is null and (j ->> 'welcome') is null) from marketing.portal_look('sup') j;

reset role;
select t.ok('welcome kept in portal_settings', (select welcome from marketing.portal_settings where tenant_id = t.i(1)) = 'Hello there');
select t.ok('changes are logged', (select count(*) from t_audit where op = 'INSERT' and who = 'id') = 6);
set role authenticated;
select t.me(10), count(company_link_save(t.i(1), 'staff', null, jsonb_build_object('name', 'n' || n, 'url', 'https://x.com'))) from generate_series(1, 26) n;
select t.no('limit', format('select company_link_save(%L, ''staff'', null, ''{"name":"x","url":"https://x.com"}'')', t.i(1)), 'You can have up to 30%');
\echo all checks passed
