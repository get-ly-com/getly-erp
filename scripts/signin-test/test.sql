\set ON_ERROR_STOP on
create schema t;
create table t.r (n int generated always as identity, name text, ok boolean);
create function t.ok(p text, b boolean) returns void language sql as $$ insert into t.r (name, ok) values (p, coalesce(b, false)) $$;
create function t.fails(p text, q text, want text) returns void language plpgsql as $$
begin execute q; perform t.ok(p || ' (no error)', false);
exception when others then perform t.ok(p || case when sqlerrm ilike '%'||want||'%' then '' else ' got: '||sqlerrm end, sqlerrm ilike '%'||want||'%'); end $$;
create function t.u(c text) returns uuid language sql immutable as $$ select (repeat(c, 8)||'-0000-4000-8000-000000000000')::uuid $$;
create function t.me(c text, sid uuid default null, ip text default null) returns void language sql as $$
  select set_config('request.jwt.claims', jsonb_strip_nulls(jsonb_build_object('sub', t.u(c), 'session_id', sid))::text, false),
         set_config('request.headers', case when ip is null then '{}' else json_build_object('cf-connecting-ip', ip)::text end, false) $$;
insert into auth.users select t.u(c), c||'@x.com' from unnest(array['a','b','c','d','e']) c;   -- a owner, b admin, c viewer, d outsider, e second owner
insert into public.tenants values (t.u('1'), 'One'), (t.u('2'), 'Two');
insert into public.tenant_members values (t.u('1'),t.u('a'),'owner'),(t.u('1'),t.u('b'),'admin'),(t.u('1'),t.u('c'),'viewer'),(t.u('1'),t.u('e'),'owner'),(t.u('2'),t.u('c'),'viewer'),(t.u('2'),t.u('a'),'owner');

-- one sign-in at a time
insert into auth.sessions (id,user_id,created_at) values (t.u('5'),t.u('c'),now()-interval '2 hours'),(t.u('6'),t.u('c'),now()-interval '1 hour');
insert into auth.sessions (id,user_id,created_at,oauth_client_id) values (t.u('7'),t.u('c'),now(),t.u('9'));
select t.me('c', t.u('5')); select t.ok('single off: old sign-in works', access.signin_ok(t.u('1')));
select t.ok('single off: nothing ended', public.my_signin_state(t.u('1'))='ok' and (select count(*) from auth.sessions)=3);
select t.ok('single off: nothing ended (after)', (select count(*) from auth.sessions)=3);
select t.me('b'); select t.fails('admin cannot turn on single', format('select public.signin_session_save(%L,true)', t.u('1')), 'Only an owner');
select t.me('a'); select public.signin_session_save(t.u('1'), true);
select t.me('c', t.u('5'));
select t.ok('old sign-in refused', not access.signin_ok(t.u('1')));
select t.ok('old sign-in still fine in other company', access.signin_ok(t.u('2')));
select t.ok('message says why', access.deny_message(t.u('1'),'crm.view') ilike '%signed in somewhere else%');
select t.ok('state replaced, ends nothing', public.my_signin_state(t.u('1'))='replaced' and (select count(*) from auth.sessions)=3);
select t.ok('state replaced, ends nothing (after)', (select count(*) from auth.sessions)=3);
select t.fails('require_network refuses', format('select access.require_network(%L)', t.u('1')), 'somewhere else');
insert into access.break_glass values (t.u('1'),t.u('c'),null,now()+interval '1 hour');
select t.ok('break glass does not revive it', not access.signin_ok(t.u('1'))); delete from access.break_glass;
select t.me('c', t.u('7')); select t.ok('connected app not refused', access.signin_ok(t.u('1')));
select t.ok('connected app ends nobody', public.my_signin_state(t.u('1'))='ok' and (select count(*) from auth.sessions)=3);
select t.ok('connected app ends nobody (after)', (select count(*) from auth.sessions)=3);
select t.me('c'); select t.ok('no session id is not refused', access.signin_ok(t.u('1')));
select t.me('d', t.u('6')); select t.ok('outsider ends nothing', public.my_signin_state(t.u('1'))='ok' and (select count(*) from auth.sessions)=3);
select t.ok('outsider ends nothing (after)', (select count(*) from auth.sessions)=3);
select t.me('c', t.u('6')); select t.ok('newest works', access.signin_ok(t.u('1')));
select t.ok('newest is told ok', public.my_signin_state(t.u('1'))='ok');
select t.ok('newest ends the old one, keeps app', (select array_agg(id order by id) from auth.sessions)=array[t.u('6'),t.u('7')]);
select t.me('c', t.u('5')); select t.ok('ended sign-in stays refused', not access.signin_ok(t.u('1')));
insert into auth.sessions (id,user_id) values (t.u('8'),t.u('b')); select t.me('b', t.u('9'));
select t.fails('replaced admin cannot change rules', format('select public.signin_protection_save(%L,5,15,3,60,5)', t.u('1')), 'somewhere else');
select t.me('a'); select public.signin_protection_save(t.u('1'),5,15,3,60,5);
select t.ok('saving lockouts keeps single on', (public.signin_protection_more(t.u('1'))->>'single_session')::boolean);
-- a password-only sign-in must not push out one that also gave its code
delete from auth.sessions where user_id=t.u('c');
insert into auth.sessions (id,user_id,created_at,aal) values (t.u('5'),t.u('c'),now()-interval '1 hour','aal2'),(t.u('6'),t.u('c'),now(),'aal1');
select t.me('c', t.u('5')); select t.ok('two-step sign-in survives a newer password-only one', access.signin_ok(t.u('1')));
select t.me('c', t.u('6')); select t.ok('password-only state', public.my_signin_state(t.u('1'))='ok');
select t.ok('password-only ends nothing', (select count(*) from auth.sessions where user_id=t.u('c'))=2);
update auth.sessions set aal='aal2' where id=t.u('6'); select t.me('c', t.u('5')); select t.ok('replaced once the new one gave its code', not access.signin_ok(t.u('1')));
select t.me('c', t.u('6')); select t.ok('new one state', public.my_signin_state(t.u('1'))='ok');
select t.ok('older two-step sign-in ended', (select count(*) from auth.sessions where user_id=t.u('c'))=1);
select t.me('a'); select public.signin_session_save(t.u('1'), false); select t.me('c', t.u('5')); select t.ok('off again: works', access.signin_ok(t.u('1')));

-- login end dates
select t.me('c'); select t.fails('viewer cannot set', format('select public.signin_expiry_save(%L,%L,now()+interval ''1 day'')', t.u('1'),t.u('b')), 'Only owners and admins');
select t.me('b'); select t.fails('not yourself', format('select public.signin_expiry_save(%L,%L,null)', t.u('1'),t.u('b')), 'your own');
select t.fails('not an owner', format('select public.signin_expiry_save(%L,%L,now()+interval ''1 day'')', t.u('1'),t.u('a')), 'Owners can');
select t.fails('not an outsider', format('select public.signin_expiry_save(%L,%L,now()+interval ''1 day'')', t.u('1'),t.u('d')), 'not in this company');
select t.fails('not in the past', format('select public.signin_expiry_save(%L,%L,now()-interval ''1 day'')', t.u('1'),t.u('c')), 'future');
select t.me('a'); select public.signin_expiry_save(t.u('1'),t.u('b'),now()+interval '1 day'); select public.signin_expiry_save(t.u('1'),t.u('b'),null);
select t.ok('cleared', not exists(select 1 from access.member_expiry));
select t.me('b'); select public.signin_expiry_save(t.u('1'),t.u('c'),now()+interval '1 day');
select t.ok('listed', jsonb_array_length(public.signin_protection_more(t.u('1'))->'end_dates')=1);
select access.expiry_sweep(); select t.ok('not early', access.base_role(t.u('1'),t.u('c'))='viewer');
update access.member_expiry set ends_at=now()-interval '1 minute'; select access.expiry_sweep(); select access.blocks_sweep();
select t.ok('ended: out of the company', access.base_role(t.u('1'),t.u('c')) is null and access.base_role(t.u('2'),t.u('c'))='viewer');
select t.ok('ended: owners and admins told', (select count(*) from crm.notifications where title='A login has ended')=3);
select t.ok('ended: admin can undo', (public.signin_protection(t.u('1'))->'blocks'->0->>'can_remove')::boolean);
select t.fails('cannot rejoin by invite', format('insert into public.tenant_members values (%L,%L,''viewer'')', t.u('1'),t.u('c')), 'blocked');
select public.signin_block_remove(t.u('1'),(select id from access.blocks where removed_at is null)); select access.expiry_sweep();
select t.ok('let back in, same role, no loop', access.base_role(t.u('1'),t.u('c'))='viewer');
-- end date passes during a temporary block
select public.signin_expiry_save(t.u('1'),t.u('c'),now()+interval '1 day');
select public.signin_block_add(t.u('1'),'person',null,t.u('c'),'holiday',now()+interval '1 hour');
select access.expiry_sweep(); select t.ok('end date kept while blocked', exists(select 1 from access.member_expiry));
update access.blocks set ends_at=now()-interval '1 minute' where removed_at is null; update access.member_expiry set ends_at=now()-interval '1 minute';
select access.expiry_sweep(); select access.blocks_sweep();
select t.ok('temporary block does not let an expired person in', access.base_role(t.u('1'),t.u('c')) is null);
select public.signin_block_remove(t.u('1'),(select id from access.blocks where removed_at is null));
select public.signin_block_add(t.u('1'),'person',null,t.u('c'),'holiday',now()+interval '1 hour');
select t.fails('email of a blocked person refused', format('select public.signin_email_block_add(%L,''c@x.com'',''spam'')', t.u('1')), 'block list above');
select public.signin_block_remove(t.u('1'),(select id from access.blocks where removed_at is null));
-- left the company, temporary admin, promoted to owner
select public.signin_expiry_save(t.u('1'),t.u('c'),now()+interval '1 day'); delete from public.tenant_members where tenant_id=t.u('1') and user_id=t.u('c');
select access.expiry_sweep(); select t.ok('old date dropped when they leave', not exists(select 1 from access.member_expiry));
insert into public.tenant_members values (t.u('1'),t.u('c'),'admin'); insert into core.elevations values (t.u('1'),t.u('c'),'active','viewer');
insert into access.member_expiry values (t.u('1'),t.u('c'),now()-interval '1 minute'),(t.u('1'),t.u('e'),now()-interval '1 minute'); select access.expiry_sweep();
select t.ok('comes back with own role, not borrowed', (select member_role from access.blocks where removed_at is null)='viewer');
select t.ok('owner never ended', access.base_role(t.u('1'),t.u('e'))='owner');
delete from core.elevations; select public.signin_block_remove(t.u('1'),(select id from access.blocks where removed_at is null));

-- blocked emails
select t.fails('bad email', format('select public.signin_email_block_add(%L,''nope'',''spam'')', t.u('1')), 'Use an email');
select t.fails('member email refused', format('select public.signin_email_block_add(%L,''C@x.com'',''spam'')', t.u('1')), 'already uses');
select t.fails('member domain refused', format('select public.signin_email_block_add(%L,''@x.com'',''spam'')', t.u('1')), 'already uses');
select public.signin_email_block_add(t.u('1'),' D@X.com ','rival');
select t.fails('twice', format('select public.signin_email_block_add(%L,''d@x.com'',''rival'')', t.u('1')), 'already blocked');
select t.fails('blocked email cannot join', format('insert into public.tenant_members values (%L,%L,''viewer'')', t.u('1'),t.u('d')), 'blocked list');
insert into public.tenant_members values (t.u('2'),t.u('d'),'viewer'); select t.ok('other company unaffected', true);
update auth.users set email='d@bad.org' where id=t.u('d'); select public.signin_email_block_add(t.u('1'),'@bad.org','rival firm');
select t.fails('blocked domain cannot join', format('insert into public.tenant_members values (%L,%L,''viewer'')', t.u('1'),t.u('d')), 'blocked list');
select t.me('a'); select t.fails('other company cannot remove', format('select public.signin_email_block_remove(%L,%L)', t.u('2'),(select id from access.blocked_emails limit 1)), 'already gone');
select public.signin_email_block_remove(t.u('1'), id) from access.blocked_emails;
insert into public.tenant_members values (t.u('1'),t.u('d'),'viewer'); select t.ok('unblocked can join', true); delete from public.tenant_members where user_id=t.u('d');

-- alerts
select t.me('b'); select t.fails('admin cannot change alerts', format('select public.signin_alerts_save(%L,2,true,null,null)', t.u('1')), 'Only an owner');
select t.me('a'); select t.fails('only to owner or admin', format('select public.signin_alerts_save(%L,2,true,null,%L)', t.u('1'),t.u('c')), 'owner or admin');
select t.fails('bad known address', format('select public.signin_alerts_save(%L,2,true,array[''zzz''],null)', t.u('1')), 'not an address');
create function t.login(p_ip text) returns void language sql as $$ select public.guard_login_record('k',null,t.u('c'),true,p_ip,'AE','Dubai') $$;
create function t.wrong(p_ip text, n int) returns void language sql as $$ select public.guard_login_record('k','c@x.com',null,false,p_ip) from generate_series(1,n) $$;
select t.login('1.1.1.1'); select t.login('1.1.1.2'); select t.ok('off by default', (select count(*) from net.sent)=0);
select public.signin_alerts_save(t.u('1'),2,true,array['9.9.9.0/24',' ','2001:db8::1'],null);
select t.login('1.1.1.1'); select t.ok('known address: quiet', (select count(*) from net.sent)=0);
select t.login('9.9.9.7'); select t.ok('listed range: quiet', (select count(*) from net.sent)=0);
select t.login('2.2.2.2'); select t.ok('new address: one email to both owners', (select count(*) from net.sent)=1 and (select body->'to' from net.sent) @> '["a@x.com","e@x.com"]');
select t.ok('email says who and where', (select body->>'text' from net.sent) ~ 'c@x.com.*One.*2\.2\.2\.2 \(Dubai, AE\)');
select t.login('2.2.2.2'); select t.ok('same address again: quiet', (select count(*) from net.sent)=1);
select t.login('2001:db8:1:1::5'); select t.login('2001:db8:1:1::6'); select t.ok('IPv6 neighbours count once', (select count(*) from net.sent)=2);
truncate net.sent; select public.signin_alerts_save(t.u('1'),2,true,null,t.u('b'));
select t.wrong('3.3.3.3',5); select t.ok('first lockout: quiet', (select count(*) from security.login_locks)=1 and (select count(*) from net.sent)=0);
select t.wrong('4.4.4.4',5); select t.ok('second lockout: email to chosen admin', (select jsonb_agg(body->'to') from net.sent)='[["b@x.com"]]');
select t.wrong('5.5.5.5',5); select t.ok('third: not repeated', (select count(*) from net.sent)=1);
update public.tenant_members set role='viewer' where tenant_id=t.u('1') and user_id=t.u('b'); truncate net.sent; select t.login('6.6.6.6');
select t.me('a'); select t.ok('demoted person no longer shown as chosen', public.signin_protection_more(t.u('1'))->'alerts'->>'send_to' is null);
select t.ok('chosen person demoted: owners told instead', (select body->'to' from net.sent) @> '["a@x.com"]' and not (select body->'to' from net.sent) @> '["b@x.com"]');
truncate net.sent; select t.login('7.7.0.'||g) from generate_series(1,40) g; select t.ok('at most 20 an hour', (select count(*) from security.signin_alerts where kind='new_address')=20);
delete from security.signin_alerts; alter table net.sent rename to gone; select t.login('8.8.8.8');
select t.ok('broken email never stops a sign-in', exists(select 1 from security.login_events where ip='8.8.8.8'));
drop table if exists net.none; alter table net.gone rename to sent;
select t.login(null); select t.ok('no address: no alert, recorded', exists(select 1 from security.login_events where ip is null));

-- rights
select t.ok('signed-out visitors can run none of the screen functions', not exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and (p.proname like 'signin\_%' or p.proname='my_signin_state') and has_function_privilege('anon',p.oid,'execute')));
select t.ok('signed-in people can run all 12', (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and (p.proname like 'signin\_%' or p.proname='my_signin_state') and has_function_privilege('authenticated',p.oid,'execute'))=12);
select t.ok('internal functions are closed', not exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where (n.nspname,p.proname) in (('access','expiry_end'),('access','expiry_sweep'),('access','email_blocked'),('access','session_replaced'),('security','signin_tell')) and has_function_privilege('authenticated',p.oid,'execute')));
select t.ok('tables are closed', not (has_table_privilege('authenticated','access.member_expiry','select') or has_table_privilege('authenticated','access.blocked_emails','select')
  or has_table_privilege('authenticated','access.signin_alert_rules','select') or has_table_privilege('authenticated','security.signin_alerts','select')));
select t.ok('one sweep job, both sweeps', (select count(*) from cron.job where jobname='signin-blocks-sweep' and command like '%expiry_sweep%blocks_sweep%')=1);
\pset tuples_only on
select 'FAIL '||name from t.r where not ok;
select count(*) filter (where ok)||' of '||count(*)||' passed' from t.r;
