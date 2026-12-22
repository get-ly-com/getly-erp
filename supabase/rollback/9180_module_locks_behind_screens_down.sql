-- Undo 9180 (roll the app back first: Sales targets uses crm.set_invoice_salesperson): puts back the request check from 8810 and the assistant-link check from 9071
create or replace function temp_access.check_request()
returns void language plpgsql as $function$
declare c text := pg_catalog.current_setting('request.jwt.claims', true); v_app pg_catalog.jsonb;
begin
  if c is null or pg_catalog.strpos(c, '"temp_access"') = 0 then return; end if;
  v_app := (c::pg_catalog.jsonb -> 'app_metadata') -> 'temp_access';   -- signed by the sign-in service; people can't set it
  if v_app is null then return; end if;
  perform temp_access.guard((pg_catalog.parse_ident(pg_catalog.split_part(pg_catalog.current_setting('search_path'), ',', 1)))[1], v_app);
end $function$;
do $patch$
declare d text := pg_get_functiondef('mcp.allow(uuid, mcp.tools, jsonb)'::regprocedure);
begin
  execute replace(d, E'\n  if t.kind = ''write'' and t.gate is not null then perform mcp.plan_need(p_tenant, t.gate); end if;', '');
end $patch$;
drop function if exists crm.set_invoice_salesperson(uuid, uuid, uuid);
drop function if exists mcp.plan_need(uuid, text);
drop function if exists temp_access.plan_verdict(text, text);
drop table if exists sysadmin.module_calls;
