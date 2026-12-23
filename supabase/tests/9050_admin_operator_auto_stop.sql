-- Behaviour test for 9050. Run on a local copy only; everything is rolled back.
\set ON_ERROR_STOP on
begin;
set local client_min_messages = warning;
create function pg_temp.ok(p boolean, what text) returns void language plpgsql as $$ begin if p is not true then raise exception 'FAILED: %', what; end if; raise info 'ok  %', what; end $$;
create function pg_temp.fails(q text, pattern text, what text) returns void language plpgsql as $$
begin
  begin execute q; exception when others then
    if sqlerrm ~* pattern then raise info 'ok  %', what; return; end if;
    raise exception 'FAILED: % (got: %)', what, sqlerrm;
  end;
  raise exception 'FAILED: % (nothing was refused)', what;
end $$;
create function pg_temp.act(n int) returns void language sql as $$ select set_config('request.jwt.claims', json_build_object('sub', '00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'), 'role', 'authenticated', 'aal', 'aal2')::text, true), set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'), true) $$;
create function pg_temp.states(o jsonb) returns text language sql as $$ select string_agg(i->>'company' || '=' || (i->>'state'), ',' order by i->>'company') from jsonb_array_elements(o->'items') i $$;
\set A '''00000000-0000-0000-0000-00000000000a'''
\set B '''00000000-0000-0000-0000-00000000000b'''
\set C '''00000000-0000-0000-0000-00000000000c'''
\set D '''00000000-0000-0000-0000-00000000000d'''
insert into auth.users (id, email) select ('00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'))::uuid, 'u' || n || '@e.test' from generate_series(1, 9) n;
insert into sysadmin.admins (user_id, role) values ('00000000-0000-0000-0000-000000000001', 'owner'), ('00000000-0000-0000-0000-000000000009', 'owner');
set local session_replication_role = replica;
insert into public.tenants (id, name) values (:A, 'Ajman Clean'), (:B, 'Bright Clean'), (:C, 'Cook House'), (:D, 'Demo Clean');
insert into public.tenant_members (tenant_id, user_id, role) select :A, ('00000000-0000-0000-0000-00000000000' || n)::uuid, 'owner' from generate_series(1, 4) n;
insert into public.tenant_members (tenant_id, user_id, role) select :B, ('00000000-0000-0000-0000-00000000000' || n)::uuid, 'owner' from generate_series(5, 8) n;
set local session_replication_role = origin;
insert into platform.company_env (tenant_id, environment, set_by) values (:D, 'test', null), (:A, 'live', '00000000-0000-0000-0000-000000000009');
insert into core.tenant_countries values (:A, 'AE', true), (:B, 'AE', true), (:C, 'AE', true), (:D, 'AE', true), (:C, 'GB', false);
insert into core.industry_taxonomy values ('x.deep', 'Deep cleaning');
insert into core.tenant_industry values (:A, 'x.deep'), (:B, 'commercial_cleaning'), (:C, 'restaurant'), (:D, 'x.deep');
insert into sysadmin.trial_modules (tenant_id, module_key, source, ends_at) values (:A, 'crm', 'picked', now() + interval '3 days'), (:A, 'hr', 'picked', now() - interval '1 day'), (:C, 'crm', 'picked', now() + interval '3 days');
insert into platform.company_lifecycle (tenant_id, state, next_step_at) values (:A, 'trial', now() + interval '3 days');

select pg_temp.act(2);
select pg_temp.fails($$select public.platform_op_preview('trial_extend', '{"days":7}', '{"country":"AE"}')$$, 'Not found', 'only platform admins give instructions');
select pg_temp.act(1);
select public.platform_op_preview('trial_extend', '{"days":7}', '{"country":"AE","trade":"cleaning"}', 'extend trial 7 days for all UAE cleaning companies', 'rules') as o \gset
select pg_temp.ok(pg_temp.states(:'o') = 'Ajman Clean=ready,Bright Clean=skipped', 'finds live UAE cleaning companies, and says who has no trial');
select pg_temp.ok((select ends_at from sysadmin.trial_modules where tenant_id = :A and module_key = 'crm') = now() + interval '3 days', 'a preview changes nothing');
select pg_temp.fails(format('select public.platform_op_approve(%L, 2)', :'o'::jsonb->>'id'), 'does not match', 'only what was shown can be approved');
select pg_temp.act(9);
select pg_temp.fails(format('select public.platform_op_approve(%L, 1)', :'o'::jsonb->>'id'), 'Only the person', 'and only by the person who saw it');
select pg_temp.act(1);
select pg_temp.ok(pg_temp.states(public.platform_op_approve((:'o'::jsonb->>'id')::uuid, 1)) = 'Ajman Clean=done,Bright Clean=skipped', 'approving does it');
select pg_temp.ok((select ends_at from sysadmin.trial_modules where tenant_id = :A and module_key = 'crm') = now() + interval '10 days' and (select next_step_at from platform.company_lifecycle where tenant_id = :A) = now() + interval '10 days', 'the running trial is 7 days longer');
select pg_temp.ok((select ends_at from sysadmin.trial_modules where tenant_id = :A and module_key = 'hr') = now() - interval '1 day', 'a finished trial is not started again');
select pg_temp.ok((select ends_at from sysadmin.trial_modules where tenant_id = :C) = now() + interval '3 days', 'other companies are untouched');
select pg_temp.fails(format('select public.platform_op_approve(%L, 1)', :'o'::jsonb->>'id'), 'no longer open', 'it cannot be approved twice');
select public.platform_op_undo((:'o'::jsonb->>'id')::uuid)->>'status' as st \gset
select pg_temp.ok(:'st' = 'undone' and (select ends_at from sysadmin.trial_modules where tenant_id = :A and module_key = 'crm') = now() + interval '3 days', 'undo puts it back exactly');
select pg_temp.fails(format('select public.platform_op_undo(%L)', :'o'::jsonb->>'id'), 'nothing to undo', 'once');
select pg_temp.ok((select count(*) from sysadmin.audit where action like 'instruction_%' and target_tenant = :A) = 2, 'both are in the audit log');

select pg_temp.fails($$select public.platform_op_preview('trial_extend', '{"days":7}', '{}')$$, 'which companies', 'an instruction must say who it is for');
select pg_temp.fails($$select public.platform_op_preview('trial_extend', '{"days":400}', '{"all":true}')$$, '1 to 90', 'too many days is refused');
select pg_temp.fails($$select public.platform_op_preview('delete_all', '{}', '{"all":true}')$$, 'not something', 'nothing outside the list can be asked');

insert into sysadmin.storage_limits (tenant_id, gb, reason) values (:B, 20, 'Big customer');
select public.platform_op_preview('space_set', '{"gb":"10"}', '{"all":true}') as o \gset
insert into sysadmin.storage_limits (tenant_id, gb, reason) values (:C, 7, 'Changed meanwhile');
select pg_temp.ok(pg_temp.states(public.platform_op_approve((:'o'::jsonb->>'id')::uuid, 3)) = 'Ajman Clean=done,Bright Clean=done,Cook House=changed', 'a company that changed after the preview is left alone');
update sysadmin.storage_limits set gb = 50 where tenant_id = :A;
select pg_temp.ok(pg_temp.states(public.platform_op_undo((:'o'::jsonb->>'id')::uuid)) = 'Ajman Clean=kept,Bright Clean=undone,Cook House=changed', 'undo leaves later changes alone');
select pg_temp.ok((select gb = 20 and reason = 'Big customer' from sysadmin.storage_limits where tenant_id = :B), 'the earlier limit and its reason come back');

-- Automatic stop
insert into platform.feature_flags (key, title, rollout, percent) values ('new.box', 'New box', 'percent', 50), ('full.box', 'Full box', 'all', 0);
select public.platform_op_preview('feature_set', '{"key":"new.box","on":true}', '{"name":"bright"}') as o \gset
select pg_temp.states(public.platform_op_approve((:'o'::jsonb->>'id')::uuid, 1)) as st \gset
select pg_temp.ok(:'st' = 'Bright Clean=done' and (select enabled from platform.feature_flag_overrides where tenant_id = :B), 'a feature can be switched on by instruction');
select public.platform_op_preview('feature_set', '{"key":"new.box","on":false}', '{"name":"bright"}') as o \gset
update platform.feature_flag_overrides set reason = 'Contract says so' where tenant_id = :B;
select public.platform_op_preview('feature_set', '{"key":"new.box","on":false}', '{"name":"bright"}') as o \gset
select public.platform_op_approve((:'o'::jsonb->>'id')::uuid, 1); select public.platform_op_undo((:'o'::jsonb->>'id')::uuid);
select pg_temp.ok((select enabled and reason = 'Contract says so' from platform.feature_flag_overrides where tenant_id = :B), 'undo brings back the switch and why it was set');
update public.tenants set created_at = now() where id in (:A, :B, :C);
insert into public.tenant_members (tenant_id, user_id, role) values (:C, '00000000-0000-0000-0000-000000000008', 'owner');
insert into platform.feature_signals (flag_key, tenant_id, user_id, hour, failed) select 'new.box', c, gen_random_uuid(), date_trunc('hour', now()), true from unnest(array[:A, :B, :C]::uuid[]) c, generate_series(1, 3);
select pg_temp.ok(not platform.feature_stop_check('new.box'), 'new free sign-ups cannot switch a feature off for everyone');
delete from platform.feature_signals; update public.tenants set created_at = now() - interval '30 days' where id in (:A, :B, :C);
select pg_temp.act(n), public.feature_report(:A, 'new.box', false) from generate_series(1, 4) n;
select pg_temp.act(1), public.feature_report(:A, 'new.box', true, 'boom'), public.feature_report(:A, 'new.box', true, 'boom');
select pg_temp.act(2), public.feature_report(:A, 'new.box', true), pg_temp.act(3), public.feature_report(:A, 'new.box', true), pg_temp.act(4), public.feature_report(:A, 'new.box', true);
select pg_temp.act(5), public.feature_report(:B, 'new.box', false), pg_temp.act(6), public.feature_report(:B, 'new.box', false);
select pg_temp.ok((select rollout from platform.feature_flags where key = 'new.box') = 'percent', 'one company alone cannot stop a release');
select pg_temp.act(5), public.feature_report(:A, 'new.box', true), public.feature_report(:B, 'nothing', true);
select pg_temp.ok((select count(*) from platform.feature_signals where user_id = '00000000-0000-0000-0000-000000000005') = 1, 'people can only report for their own company');
select pg_temp.act(1);
select pg_temp.ok((public.platform_flag_health()->'new.box'->>'people')::int = 6 and (public.platform_flag_health()->'new.box'->>'failed')::int = 4, 'people are counted once each');
select pg_temp.act(5), public.feature_report(:B, 'new.box', true, 'broken');
select pg_temp.ok((select rollout from platform.feature_flags where key = 'new.box') = 'percent', 'two companies are not enough');
insert into platform.feature_flag_overrides (flag_key, tenant_id, enabled, reason) values ('new.box', :C, true, 'Test');
select pg_temp.act(8), public.feature_report(:C, 'new.box', true, 'broken');
select pg_temp.ok((select rollout = 'off' and percent = 0 from platform.feature_flags where key = 'new.box'), 'errors in three companies switch it off for everyone');
select pg_temp.ok((select failed = 6 and people = 7 and rollout = 'percent' and percent = 50 from platform.feature_stops), 'what happened is kept');
select pg_temp.ok((select count(*) from crm.notifications where title like 'A feature was%') = 1 and not exists (select 1 from platform.feature_signals where flag_key = 'new.box'), 'the admin is told, and counting starts again');
select pg_temp.act(1), public.feature_report(:A, 'full.box', true), pg_temp.act(2), public.feature_report(:A, 'full.box', true), pg_temp.act(3), public.feature_report(:A, 'full.box', true), pg_temp.act(5), public.feature_report(:B, 'full.box', true), pg_temp.act(6), public.feature_report(:B, 'full.box', true);
select pg_temp.ok((select rollout from platform.feature_flags where key = 'full.box') = 'all', 'a feature already given to everyone is not switched off');
select pg_temp.act(1), public.platform_flag_stop_save('new.box', null, 5);
update platform.feature_flags set rollout = 'percent', percent = 50 where key = 'new.box';
select pg_temp.act(n), public.feature_report(case when n < 5 then :A else :B end::uuid, 'new.box', true) from generate_series(1, 8) n;
select pg_temp.ok((select rollout from platform.feature_flags where key = 'new.box') = 'percent', 'the automatic stop can be turned off for a feature');

select pg_temp.ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where p.proname ~ '^(platform_op|platform_flag_(health|stop)|feature_report|op_|feature_(count|stop|signals))' and n.nspname in ('public', 'platform') and has_function_privilege('anon', p.oid, 'execute')), 'nothing here is open to visitors');
select pg_temp.ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'platform' and p.proname ~ '^(op_|feature_(count|stop|signals))' and has_function_privilege('authenticated', p.oid, 'execute')), 'inner functions are closed to signed-in people');
rollback;
