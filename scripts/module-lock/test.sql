-- Tests 9180 inside a transaction that always ends in an error, so nothing is kept. Run after the migration in the same transaction.
create or replace function pg_temp.act(p uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p, 'role','authenticated','aal','aal2')::text, true), set_config('request.jwt.claim.sub', p::text, true) $$;
-- One request as the API makes it: sign-in, method, path, schema, then the check, then the statement, all as "authenticated"
create or replace function pg_temp.req(p uuid, p_method text, p_schema text, p_path text, p_sql text default null) returns text language plpgsql as $$
declare v text := 'ok';
begin
  begin
    perform pg_temp.act(p); perform set_config('request.method', p_method, true), set_config('request.path', p_path, true), set_config('search_path', p_schema || ', public, extensions', true);
    set local role authenticated;
    perform temp_access.check_request();
    if p_sql is not null then execute p_sql; end if;
    if current_setting('transaction_read_only') = 'on' then v := 'ok, look only'; end if;
    raise exception using errcode = 'ZZ001', message = v;
  exception when sqlstate 'ZZ001' then v := sqlerrm; when others then v := case sqlstate when 'PT403' then 'REFUSED' else sqlstate || ' ' || left(sqlerrm, 90) end; end;
  reset role; perform set_config('search_path', '', true);
  return v;
end $$;
do $t$
declare a uuid := gen_random_uuid(); t uuid; o jsonb := '{}'; n int; x record; t0 timestamptz; bad int := 0; v text;
  ins text; cu uuid; inv uuid;
begin
  insert into auth.users (id,email,email_confirmed_at,aud,role) values (a,'ann@rehearsal-9180.example',now(),'authenticated','authenticated');
  perform pg_temp.act(a);
  t := (public.create_tenant('Rehearsal 9180')).id;
  ins := format('insert into inventory.items (tenant_id, sku, name) values (%L, gen_random_uuid()::text, ''Bolt'')', t);
  insert into accounting.customers (tenant_id, name) values (t, 'Buyer') returning id into cu;
  insert into accounting.invoices (tenant_id, customer_id, invoice_number, invoice_date, status, line_items, amount, currency)
  values (t, cu, 'R-1', current_date, 'draft', '[{"description":"Work","quantity":1,"unit_price":10}]', 10, 'GBP') returning id into inv;
  o := o || jsonb_build_object('calls', (select count(*) from sysadmin.module_calls),
   '1 free: add stock item', pg_temp.req(a,'POST','inventory','/items',ins),
   '1b encoded name', pg_temp.req(a,'POST','inventory','/item%73',ins),
   '1c trailing slash', pg_temp.req(a,'POST','inventory','/items/',ins),
   '2 free: read stock', pg_temp.req(a,'GET','inventory','/items','select 1 from inventory.items'),
   '3 free: pay run', pg_temp.req(a,'POST','hr','/rpc/create_pay_run',null),
   '4 free: preview still opens', pg_temp.req(a,'POST','core','/rpc/my_modules',format('select core.my_modules(%L)',t)),
   '5 free: CRM lead', pg_temp.req(a,'POST','crm','/leads',format('insert into crm.leads (tenant_id, name) values (%L, ''Lead'')',t)),
   '6 free: CRM onboarding', pg_temp.req(a,'POST','projects','/rpc/onboarding_save',null),
   '7 free: CRM inbox reply', pg_temp.req(a,'POST','chat','/rpc/email_reply',null),
   '8 free: customer', pg_temp.req(a,'POST','accounting','/customers',format('insert into accounting.customers (tenant_id, name) values (%L, ''Cust'')',t)),
   '9a free: add employee', pg_temp.req(a,'POST','hr','/rpc/save_employee',null),
   '9b free: CRM quote', pg_temp.req(a,'POST','crm','/rpc/save_quote',null),
   '9c free: ESG preview', pg_temp.req(a,'POST','grc','/rpc/esg_report',format('select grc.esg_report(%L, 2026)',t)),
   '9d free: solvency preview', pg_temp.req(a,'POST','accounting','/rpc/solvency_report',null),
   '9e free: change an invoice', pg_temp.req(a,'POST','accounting','/invoices',null),
   '9f free: credit a salesperson', pg_temp.req(a,'POST','crm','/rpc/set_invoice_salesperson',format('select crm.set_invoice_salesperson(%L,%L,%L)',t,inv,a)),
   '9 free: ask for a trial', pg_temp.req(a,'POST','public','/rpc/request_modules',format('select public.request_modules(%L,''{hr}'',''email'',null,''Ann'')',t)));
  begin perform mcp.plan_need(t,'projects.create'); v:='NOT REFUSED'; exception when others then v:=left(sqlerrm,32); end; o := o || jsonb_build_object('10 AI link: project', v);
  begin perform mcp.plan_need(t,'crm.create'); v:='ok'; exception when others then v:=sqlerrm; end; o := o || jsonb_build_object('11 AI link: lead', v);
  perform pg_temp.act(a); perform public.start_trial(t,'{inventory,projects}');
  o := o || jsonb_build_object('12 trial: add stock item', pg_temp.req(a,'POST','inventory','/items',ins), '13 trial of stock, not HR', pg_temp.req(a,'POST','hr','/rpc/create_pay_run',null));
  update sysadmin.trial_modules set ends_at = now() - interval '1 minute' where tenant_id = t;
  o := o || jsonb_build_object('14 trial over: add', pg_temp.req(a,'POST','inventory','/items',ins), '15 trial over: read', pg_temp.req(a,'GET','inventory','/items','select 1 from inventory.items'));
  insert into sysadmin.tenant_plans (tenant_id, plan) values (t,'paid') on conflict (tenant_id) do update set plan='paid';
  o := o || jsonb_build_object('16 upgraded: add', pg_temp.req(a,'POST','inventory','/items',ins), '17 upgraded: pay run', pg_temp.req(a,'POST','hr','/rpc/create_pay_run',null));
  -- every real owner, admin and member: nobody may be refused anything
  n := 0;
  for x in select distinct m.user_id from public.tenant_members m where m.user_id <> a loop
    n := n + 1; perform pg_temp.act(x.user_id);
    if temp_access.plan_verdict('hr','/rpc/create_pay_run') <> 'open' or temp_access.plan_verdict('accounting','/invoices') <> 'open' then bad := bad + 1; end if;
  end loop;
  perform pg_temp.act(a); t0 := clock_timestamp();
  perform set_config('request.method','POST',true), set_config('request.path','/invoices',true), set_config('search_path','accounting, public',true);
  for i in 1..200 loop perform temp_access.check_request(); end loop;
  o := o || jsonb_build_object('people checked', n, 'people wrongly locked', bad, 'ms per request', round((extract(epoch from clock_timestamp()-t0)*1000/200)::numeric,2));
  raise exception 'REHEARSAL %', (select string_agg(e.kk||' = '||e.vv, E'\n' order by length(split_part(e.kk,' ',1)), e.kk) from jsonb_each_text(o) e(kk,vv));
end $t$;
