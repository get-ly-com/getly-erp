begin;
create function pg_temp.ok(p boolean, what text) returns void language plpgsql as $$ begin if p is not true then raise exception 'FAILED: %', what; end if; raise info 'ok  %', what; end $$;
create function pg_temp.fails(q text, pattern text, what text) returns void language plpgsql as $$ begin
  begin execute q; exception when others then if sqlerrm ~* pattern then raise info 'ok  %', what; return; end if; raise exception 'FAILED: % (got: %)', what, sqlerrm; end;
  raise exception 'FAILED: % (nothing was refused)', what; end $$;
create function pg_temp.t(n int) returns uuid language sql immutable as $$ select ('00000000-0000-0000-0000-0000000001' || lpad(n::text, 2, '0'))::uuid $$;
create function pg_temp.act(n int, aal text default 'aal2') returns void language sql as $$ select set_config('request.jwt.claims', json_build_object('sub', '00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'), 'aal', aal)::text, true) $$;
create function pg_temp.locked(n int) returns boolean language sql as $$ select access.lifecycle_block(pg_temp.t(n), 'crm.edit') is not null and access.lifecycle_block(pg_temp.t(n), 'crm.view') is null $$;
create function pg_temp.st(n int) returns text language sql as $$ select l.state || case when t.is_active then '+' else '-' end from public.tenants t left join platform.company_lifecycle l on l.tenant_id = t.id where t.id = pg_temp.t(n) $$;
create function pg_temp.sus(n int, a boolean, r text default 'late') returns void language sql as $$ select public.platform_set_company_active(pg_temp.t(n), a, r) $$;
create function pg_temp.api(n int, s text) returns int language sql as $$ select (platform.api_company_update(row('00000000-0000-0000-0000-0000000000c1', 'Key', array['status'], null)::platform.api_clients, pg_temp.t(n), jsonb_build_object('status', s)) ->> 'status')::int $$;
create function pg_temp.bykey(n int) returns boolean language plpgsql as $$ begin return (select suspended_by_key from platform.api_companies where tenant_id = pg_temp.t(n)); end $$;
insert into public.tenants (id, name) select pg_temp.t(n), 'Co ' || n from generate_series(1, 20) n;

-- companies tab
select pg_temp.act(9);
select pg_temp.sus(1, false);
select pg_temp.ok(pg_temp.locked(1) and pg_temp.st(1) = 'suspended-', 'Suspend makes the company read-only');
select pg_temp.ok((select count(*) = 1 from platform.company_lifecycle_events where tenant_id = pg_temp.t(1) and reason = 'late' and actor_id is not null), 'the history has who and why');
select pg_temp.ok((select count(*) = 1 from sysadmin.audit where target_tenant = pg_temp.t(1) and action = 'company_suspended'), 'the audit log has it');
select pg_temp.sus(1, false);
select pg_temp.ok((select count(*) = 1 from platform.company_lifecycle_events where tenant_id = pg_temp.t(1)), 'suspending twice changes nothing');
select pg_temp.sus(1, true, null);
select pg_temp.ok(not pg_temp.locked(1) and pg_temp.st(1) = 'active+', 'Reactivate opens it again');
select pg_temp.sus(1, true);
select pg_temp.ok((select count(*) = 2 from platform.company_lifecycle_events where tenant_id = pg_temp.t(1)), 'reactivating twice changes nothing');
select pg_temp.ok(pg_temp.locked(2) is false, 'other companies are not touched');
insert into platform.company_lifecycle (tenant_id, state) values (pg_temp.t(3), 'past_due');
select pg_temp.sus(3, true);
select pg_temp.ok(pg_temp.st(3) = 'past_due+', 'Reactivate does not wipe an overdue payment');
insert into platform.company_lifecycle (tenant_id, state) values (pg_temp.t(4), 'deleted'); update public.tenants set is_active = false where id = pg_temp.t(4);
select pg_temp.fails($$select pg_temp.sus(4, true)$$, 'being closed or is closed', 'a closed company cannot be reactivated');
select pg_temp.sus(4, false);
select pg_temp.ok(pg_temp.st(4) = 'deleted-', 'suspending a closed company leaves it closed');
insert into platform.company_lifecycle (tenant_id, state) values (pg_temp.t(5), 'active'); update public.tenants set is_active = false where id = pg_temp.t(5);
select pg_temp.sus(5, false);
select pg_temp.ok(pg_temp.locked(5), 'a company marked by hand is locked properly');
update public.tenants set is_active = false where id = pg_temp.t(6);
select pg_temp.sus(6, true);
select pg_temp.ok(not pg_temp.locked(6) and (select is_active from public.tenants where id = pg_temp.t(6)), 'a company marked by hand can be reactivated');
select pg_temp.fails($$select pg_temp.sus(7, null)$$, 'suspend or reactivate', 'an empty choice is refused');
select pg_temp.fails($$select public.platform_set_company_active(gen_random_uuid(), false, 'x')$$, 'Not found', 'an unknown company is refused');
select pg_temp.act(1);
select pg_temp.fails($$select pg_temp.sus(7, false)$$, 'Not found', 'someone who is not an admin is refused');
select pg_temp.act(9, 'aal1');
select pg_temp.fails($$select pg_temp.sus(7, false)$$, 'Two-factor', 'an admin without two-step sign-in is refused');

select pg_temp.act(9);
insert into platform.company_lifecycle (tenant_id, state, next_step_at) values (pg_temp.t(13), 'trial', '2027-03-01'), (pg_temp.t(14), 'past_due', '2027-03-02'), (pg_temp.t(15), 'export_window', '2027-03-03');
select pg_temp.sus(13, false), pg_temp.sus(14, false);
select pg_temp.ok((select bool_and(state = 'suspended' and next_step_at is null) from platform.company_lifecycle where tenant_id in (pg_temp.t(13), pg_temp.t(14))), 'a suspension stays until someone ends it: no countdown to closing');
select pg_temp.sus(13, true), pg_temp.sus(14, true);
select pg_temp.ok(pg_temp.st(13) = 'trial+' and (select next_step_at = '2027-03-01' and resume_state is null from platform.company_lifecycle where tenant_id = pg_temp.t(13)), 'a trial comes back with its own end date');
select pg_temp.ok(pg_temp.st(14) = 'past_due+' and pg_temp.locked(14) and (select next_step_at = '2027-03-02' from platform.company_lifecycle where tenant_id = pg_temp.t(14)), 'an overdue payment comes back too');
select pg_temp.fails($$select pg_temp.sus(15, true)$$, 'being closed or is closed', 'one click cannot cancel a closing');

-- the partner's key
insert into platform.api_companies (tenant_id) select pg_temp.t(n) from generate_series(16, 17) n;
select pg_temp.api(16, 'suspended'), pg_temp.api(17, 'suspended');
select pg_temp.act(9);
select public.platform_lifecycle_set(pg_temp.t(16), 'export_window', 'closing');
select public.platform_lifecycle_set(pg_temp.t(16), 'suspended', 'fraud, keep locked');
select pg_temp.sus(17, false, 'fraud');
select pg_temp.ok((select reason = 'fraud' from platform.company_lifecycle where tenant_id = pg_temp.t(17)), 'the newer reason is kept');
select set_config('request.jwt.claims', '', true);
select pg_temp.ok(pg_temp.api(16, 'active') = 409 and pg_temp.api(17, 'active') = 409, 'a key cannot reopen what ErpJoy then locked itself');
select pg_temp.ok(pg_temp.locked(16) and pg_temp.locked(17), 'and both stay locked');
select set_config('request.jwt.claims', '', true);
insert into platform.api_companies (tenant_id) select pg_temp.t(n) from generate_series(8, 12) n;
select pg_temp.ok(pg_temp.api(8, 'suspended') = 200, 'key asks suspended: answer 200');
select pg_temp.ok(pg_temp.locked(8) and pg_temp.bykey(8), 'a key can suspend, and it locks');
select pg_temp.ok(pg_temp.api(8, 'active') = 200, 'key asks active: answer 200');
select pg_temp.ok(pg_temp.st(8) = 'active+' and not pg_temp.bykey(8), 'the key can reopen what it suspended');
select pg_temp.act(9); select pg_temp.sus(9, false); select set_config('request.jwt.claims', '', true);
select pg_temp.ok(pg_temp.api(9, 'active') = 409, 'key asks active: answer 409');
select pg_temp.ok(pg_temp.locked(9), 'a key cannot reopen what ErpJoy suspended');
insert into platform.company_lifecycle (tenant_id, state) values (pg_temp.t(10), 'past_due');
select pg_temp.ok(pg_temp.api(10, 'suspended') = 409, 'key asks suspended: answer 409');
select pg_temp.ok(pg_temp.st(10) = 'past_due+', 'a key cannot use suspend to clear an overdue payment');
select pg_temp.api(11, 'suspended');
select pg_temp.act(9); select public.platform_lifecycle_set(pg_temp.t(11), 'export_window', 'closing'); select set_config('request.jwt.claims', '', true);
select pg_temp.ok(pg_temp.api(11, 'active') = 409, 'key asks active: answer 409');
select pg_temp.ok(pg_temp.st(11) = 'export_window-', 'a key cannot reopen a company ErpJoy is closing');
select pg_temp.ok(pg_temp.api(12, 'active') = 200, 'key asks active: answer 200');
select pg_temp.ok(pg_temp.st(12) is null, 'asking for the status it already has changes nothing');

select pg_temp.ok(not has_function_privilege('authenticated', 'platform.company_stop(uuid,boolean,text)', 'execute') and not has_function_privilege('anon', 'platform.company_stop(uuid,boolean,text)', 'execute')
  and not has_function_privilege('anon', 'public.platform_set_company_active(uuid,boolean,text)', 'execute') and has_function_privilege('authenticated', 'public.platform_set_company_active(uuid,boolean,text)', 'execute'), 'only the right people can call these');
rollback;
