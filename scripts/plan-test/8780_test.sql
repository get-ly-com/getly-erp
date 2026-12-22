\set ON_ERROR_STOP on
\pset pager off
begin;
set local client_min_messages = warning;
\i /tmp/8780/8780_prereq.sql
\i /tmp/8780/8780.sql
create or replace function pg_temp.act(p uuid, aal text default 'aal2') returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p, 'role','authenticated','aal',aal)::text, true), set_config('request.jwt.claim.sub', p::text, true) $$;
create or replace function pg_temp.fails(q text, want text) returns void language plpgsql as $$
begin
  begin execute q; exception when others then
    if sqlerrm not ilike '%'||want||'%' then raise exception 'WRONG ERROR for %: %', q, sqlerrm; end if;
    raise notice 'ok refused: %', sqlerrm; return; end;
  raise exception 'SHOULD HAVE FAILED: %', q; end $$;
create or replace function pg_temp.ok(b boolean, what text) returns void language plpgsql as $$
begin if b is not true then raise exception 'FAILED: %', what; end if; raise notice 'ok %', what; end $$;
set local client_min_messages = notice;
do $t$
declare u uuid[] := array(select gen_random_uuid() from generate_series(1,8)); mails text[] := array['desk@erpjoy.com','ann@acme-test.com','bob@acme-test.com','jo.hn+a@gmail.com','john@gmail.com','sue@gmail.com','late@beta-test.com','zed@btinternet.com'];
  i int; t uuid; t2 uuid; j jsonb; n int; r record; desk uuid := core.sales_desk();
begin
  for i in 1..8 loop
    insert into auth.users (id, email, email_confirmed_at, aud, role) values (u[i], mails[i], case when i=7 then null else now() end, 'authenticated','authenticated');
  end loop;
  insert into public.tenants (id, name) values (desk, 'Desk'); insert into public.tenant_members (tenant_id,user_id,role) values (desk,u[1],'owner');
  insert into sysadmin.tenant_plans values (desk,'paid'); insert into sysadmin.admins (user_id) values (u[1]);

  perform pg_temp.act(u[2]);
  perform pg_temp.ok((public.signup_check()->>'ok')::boolean, 'new person may sign up');
  t := (public.create_tenant('Acme')).id;
  j := core.my_modules(t);
  perform pg_temp.ok(j->'modules' ? 'crm' and j->>'modules_limit'='1' and (j->>'trial_picks_left')='2', 'CRM on by itself, 2 picks left');
  perform pg_temp.fails(format('select core.set_modules(%L, ''{crm,inventory}'')',t), 'doesn''t include Inventory');
  perform pg_temp.fails(format('select core.set_modules(%L, ''{hr}'')',t), 'doesn''t include HR');
  perform pg_temp.fails(format('select public.start_trial(%L, ''{hr,inventory,projects}'')',t), 'choose 2 more');
  perform pg_temp.fails(format('select public.start_trial(%L, ''{}'')',t), 'Choose a module');
  perform pg_temp.fails(format('select public.start_trial(%L, ''{nope}'')',t), 'no module called');
  perform accounting.install_industry_pack(t, 'construction');
  j := core.my_modules(t);
  perform pg_temp.ok(not (j->'modules' ?| array['accounting','inventory','projects','hr']) and j->'modules' ? 'crm', 'a trade pack switches on nothing extra');
  j := public.start_trial(t, '{inventory}');
  perform pg_temp.ok(j->'modules' ? 'inventory' and j->>'trial_picks_left'='1' and j#>>'{trial,days_left}'='15', 'first pick on, 1 left');
  j := public.start_trial(t, '{pos}');
  perform pg_temp.ok(j->'modules' ?& array['inventory','shop','crm'] and j->>'trial_picks_left'='0', 'second pick on (alias), none left');
  perform pg_temp.fails(format('select public.start_trial(%L, ''{hr}'')',t), 'used your free trial');
  j := core.set_modules(t, '{crm,shop}');
  perform pg_temp.ok(not (j->'modules' ? 'inventory') and j->>'trial_picks_left'='0', 'switching a pick off does not free it');
  j := core.set_modules(t, '{crm,shop,inventory}');
  j := public.start_trial(t, '{inventory}'); perform pg_temp.ok(j->>'trial_picks_left'='0', 'retrying the same pick is harmless');

  perform pg_temp.fails(format('select public.request_modules(%L, ''{hr}'')',t), 'how we should contact');
  perform pg_temp.fails(format('select public.request_modules(%L, ''{hr}'', ''whatsapp'')',t), 'phone number');
  perform pg_temp.fails(format('select public.request_modules(%L, ''{crm}'', ''email'')',t), 'already have');
  j := public.request_modules(t, '{hr}', 'whatsapp', '+971 50 123 4567', 'Ann Lee');
  perform pg_temp.ok(j->'requested' ? 'hr' and j#>>'{contact,phone}'='+971501234567', 'request saved');
  j := public.request_modules(t, '{projects}');
  j := public.request_modules(t, '{projects}');
  select count(*) into n from crm.leads where tenant_id=desk and campaign='module-trial';
  perform pg_temp.ok(n=1, 'three clicks, one lead');
  select l.*, a.subject, a.kind, a.owner_id ao, a.due_on into r from crm.leads l join crm.activities a on a.lead_id=l.id where l.tenant_id=desk;
  raise notice 'lead: % | % | % | % | %', r.name, r.email, r.phone, r.company_name, r.notes; raise notice 'task: % %', r.kind, r.subject;
  perform pg_temp.ok(r.owner_id=u[1] and r.ao=u[1] and r.due_on=current_date, 'lead and task belong to the desk, due today');
  select count(*) into n from crm.activities where tenant_id=desk; perform pg_temp.ok(n=1,'one task');
  perform pg_temp.fails('select public.create_tenant(''Acme 2'')', 'already has a free');

  perform pg_temp.act(u[3]);
  perform pg_temp.ok(public.signup_check()->>'message' like '%acme-test.com%', 'colleague is told before the form');
  perform pg_temp.fails('select public.create_tenant(''Acme B'')', 'already runs your company');
  perform pg_temp.fails(format('select public.request_modules(%L, ''{hr}'', ''email'')',t), 'Only owners');
  perform pg_temp.fails(format('select public.platform_give_trial(%L, ''{hr}'')',t), 'Not found');
  perform pg_temp.ok(sysadmin.company_mail_domain('a@rediffmail.com') is null and sysadmin.company_mail_domain('a@yahoo.co.in') is null
    and sysadmin.company_mail_domain('a@live.acme.com')='live.acme.com', 'provider list');
  update auth.users set email='bob@mail.acme-test.com' where id=u[3];
  perform pg_temp.fails('select public.create_tenant(''Acme C'')', 'ask them to upgrade and invite you');
  perform pg_temp.act(u[4]); t2 := (public.create_tenant('John A')).id;
  perform pg_temp.act(u[5]); perform pg_temp.fails('select public.create_tenant(''John B'')', 'already has a free');
  perform pg_temp.act(u[6]); perform public.create_tenant('Sue');
  perform pg_temp.act(u[8]); perform public.create_tenant('Zed'); raise notice 'ok shared mailbox providers do not block each other';
  perform pg_temp.act(u[7]); perform pg_temp.fails('select public.create_tenant(''Late'')', 'Confirm your email');

  perform pg_temp.act(u[1]);
  j := public.platform_module_requests(); perform pg_temp.ok(jsonb_array_length(j)=1 and jsonb_array_length(j#>'{0,modules}')=2, 'admin sees one company, two modules');
  j := public.platform_give_trial(t, '{hr}', 10); perform pg_temp.ok(jsonb_array_length(j#>'{0,modules}')=1, 'given one leaves one');
  perform pg_temp.act(u[2]); j := core.my_modules(t);
  perform pg_temp.ok(j->'modules' ? 'hr' and not (j->'requested' ? 'hr'), 'given module is on');
  update sysadmin.trial_modules set ends_at = now() - interval '1 minute' where tenant_id=t and source='pick';
  update sysadmin.tenant_trials set ends_at = now() - interval '1 minute' where tenant_id=t;
  j := core.my_modules(t);
  perform pg_temp.ok(j->'plan_locked' ?& array['inventory','shop'] and j->'modules' ?& array['crm','hr'] and j->>'trial_picks_left'='0', 'picks lock at the end; CRM and the given one stay');
  perform core.set_modules(t, '{crm,hr}');
  update sysadmin.tenant_plans set plan='paid' where tenant_id=t; j := core.my_modules(t);
  perform pg_temp.ok(j->'modules' ?& array['inventory','shop','hr'] and j->'modules_limit'='null'::jsonb, 'upgrade unlocks everything kept');
  perform public.create_tenant('Acme Branch'); raise notice 'ok a paying owner can add a company';
  raise notice 'ALL PASSED';
end $t$;
\if :{?down}
\i /tmp/8780/down.sql
select 'rollback script runs' as r;
\endif
rollback;
