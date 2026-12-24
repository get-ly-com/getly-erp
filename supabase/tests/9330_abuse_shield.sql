-- Behaviour test for 9330 and 9340. Run on a local copy only; everything is rolled back.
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
create function pg_temp.act(n int) returns void language sql as $$ select set_config('request.jwt.claims', json_build_object('sub', '00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'), 'role', 'authenticated')::text, true), set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'), true) $$;
\set A '''00000000-0000-0000-0000-00000000000a'''
\set B '''00000000-0000-0000-0000-00000000000b'''
create function pg_temp.reset() returns void language sql as $$ select set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true) $$;
create function pg_temp.aal2() returns void language sql as $$ select pg_temp.act(9), set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000009","role":"authenticated","aal":"aal2"}', true) $$;
\set D '''00000000-0000-0000-0000-00000000000d'''
insert into auth.users (id, email, email_confirmed_at) select ('00000000-0000-0000-0000-0000000000' || lpad(n::text, 2, '0'))::uuid, 'u' || n || '@e.test', now() from generate_series(1, 9) n;
insert into sysadmin.admins (user_id, role) values ('00000000-0000-0000-0000-000000000009', 'owner');
set local session_replication_role = replica;
insert into public.tenants (id, name, created_at) values (:A, 'Alpha Cleaning', now() - interval '1 day'), (:B, 'Beta Foods', now() - interval '90 days'), (:D, 'ErpJoy desk', now() - interval '900 days');
insert into public.tenant_members (tenant_id, user_id, role) values (:A, '00000000-0000-0000-0000-000000000001', 'owner'), (:B, '00000000-0000-0000-0000-000000000003', 'owner'), (:D, '00000000-0000-0000-0000-000000000009', 'owner');
insert into sysadmin.tenant_plans (tenant_id, plan) values (:A, 'free'), (:B, 'paid') on conflict (tenant_id) do update set plan = excluded.plan;
set local session_replication_role = origin;
load 'safeupdate';   -- as on live: a change with no "where" is refused when the app asks for it
select vault.create_secret('x', n) from unnest(array['resend_api_key', 'reminder_email_from']) n where not exists (select 1 from vault.secrets v where v.name = n);
update platform.shield_settings set free_new = 3, free_daily = 5, paid_new = 8, paid_daily = 10, human_check = false where id;

-- Daily limit
select pg_temp.ok(platform.mail_limit(:A) = 3 and platform.mail_limit(:B) = 10 and platform.mail_limit(:D) is null, 'new free, older paid and our own company get the right limit');
select docs.share_mail(:A, 'x@y.test', 's', 't') as r1 \gset
select docs.share_mail(:A, 'x@y.test', 's', 't') as r2 \gset
select docs.share_mail(:A, 'x@y.test', 's', 't') as r3 \gset
select docs.share_mail(:A, 'x@y.test', 's', 't') as r4 \gset
select pg_temp.ok(:'r1' and :'r2' and :'r3' and not :'r4', 'the fourth email of the day is not sent');
select pg_temp.ok((select count(*) from net.sent) = 3, 'exactly three left the building');
select pg_temp.ok((select sent = 3 and held = 1 from platform.mail_days where tenant_id = :A), 'the day is counted, held ones too');
select docs.share_mail(:D, 'x@y.test', 's', 't') as r \gset
select pg_temp.ok(:'r', 'our own alerts always go out');
select docs.share_mail(:B, 'x@y.test', 's', 't') as r \gset
update platform.mail_days set sent = 0 where tenant_id = :B;
select pg_temp.fails(format('select crm.start_email(%L, %L)', :A, 'q@y.test'), 'more email right now', 'a CRM email over the limit says so');

-- Queues: over the limit they wait, others go on
insert into accounting.reminder_log (tenant_id, to_address) select :A, 'a' || g from generate_series(1, 60) g;
insert into accounting.reminder_log (tenant_id, to_address) select :B, 'b' || g from generate_series(1, 12) g;
select accounting.send_reminders()->>'sent' as n \gset
select pg_temp.ok(:'n' = '10', 'a full company does not block the others, and each stops at its own limit');
select pg_temp.ok((select count(*) from accounting.reminder_log where status = 'queued' and tenant_id = :A) = 60 and (select count(*) from accounting.reminder_log where status = 'queued' and tenant_id = :B) = 2, 'the rest wait, nothing is lost');
update platform.mail_days set sent = 0 where true;
insert into marketing.sends (tenant_id, kind) select :B, 'campaign' from generate_series(1, 15);
insert into marketing.sends (tenant_id, kind) select :A, 'campaign' from generate_series(1, 2);
select marketing.send_queue()->>'sent' as n \gset
select pg_temp.ok(:'n' = '12', 'campaigns share the same limit');
select pg_temp.ok((select sent from platform.mail_days where tenant_id = :B) = 10 and (select sent from platform.mail_days where tenant_id = :A) = 2, 'campaign emails are counted per company');
select marketing.send_queue()->>'sent' as n \gset
select pg_temp.ok(:'n' = '0', 'nothing more goes out that day');

select pg_temp.ok((select held = 0 from platform.mail_days where tenant_id = :B), 'queued emails that wait are not called refused');
insert into marketing.sends (tenant_id, kind) select :B, 'transactional' from generate_series(1, 14);
select marketing.send_queue()->>'sent' as n \gset
select pg_temp.ok(:'n' = '10', 'order confirmations still go when campaigns used the day up, with an equal limit of their own');
select pg_temp.ok((select sent = 10 and auto = 10 from platform.mail_days where tenant_id = :B), 'and are counted apart');
insert into public.tenants (id, name) values ('00000000-0000-0000-0000-0000000000c5', 'Alpha Cleaning (Sandbox)');
insert into integrations.sandboxes (parent_tenant_id, sandbox_tenant_id) values (:A, '00000000-0000-0000-0000-0000000000c5');
select docs.share_mail('00000000-0000-0000-0000-0000000000c5', 'x@y.test', 's', 't') as r \gset
select pg_temp.ok(not :'r', 'a practice company sends nothing');
delete from marketing.sends where true;

-- A long queue stays quick
insert into marketing.sends (tenant_id, kind, address) select :A, 'campaign', 'q' from generate_series(1, 50000);
select count(platform.mail_take(:A)) from generate_series(1, 5);
select clock_timestamp() as t0 \gset
select marketing.send_queue()->>'sent' as n \gset
select pg_temp.ok(:'n' = '0' and clock_timestamp() - :'t0'::timestamptz < interval '2 seconds', '50,000 waiting emails are checked in under two seconds');
delete from marketing.sends where address = 'q';

-- Names
select pg_temp.ok(platform.name_like(n) is not null, 'held: ' || n) from unnest(array['ErpJoy Support', 'ERP-JOY', 'ErpJ0y Ltd', 'ЕrpJоy', 'HSBC', 'HSBC UK', 'PayPal Billing', 'Paypa1', 'Apple', 'Apple Support', 'Chase Bank', 'HMRC refunds', 'HSBCBank', 'PayPalSupport', 'Pay Pal Billing', 'H.S.B.C. Bank', 'HSBC1', 'PáyPal', 'ErpJóy', 'Microsoft365', 'Pay​Pal']) n;
select pg_temp.ok(platform.name_like(n) is null, 'fine: ' || n) from unnest(array['Alpha Cleaning', 'Apple Tree Nursery', 'Pineapple Foods', 'Wise Owl Tutors', 'Chase Farm Shop', 'Visage Hair', 'Upside Ltd', 'Santa Fe Tiles', 'Café Zoë', 'Studio 54', 'Interpolation Labs', 'شركة النور', '']) n;
insert into public.tenants (id, name) values ('00000000-0000-0000-0000-0000000000c1', 'PayPal Refunds');
select pg_temp.ok((select paused and why = 'name' from platform.shield_companies where tenant_id = '00000000-0000-0000-0000-0000000000c1'), 'a lookalike company is made, but its email waits');
select docs.share_mail('00000000-0000-0000-0000-0000000000c1', 'x@y.test', 's', 't') as r \gset
select pg_temp.ok(not :'r', 'and sends nothing');
update public.tenants set name = 'ErpJoy Billing' where id = :A;
select pg_temp.ok(platform.mail_paused(:A), 'renaming to a lookalike is caught too');
update public.tenants set name = 'Alpha Cleaning' where id = :A;
select pg_temp.ok(not platform.mail_paused(:A), 'going back to a clean name opens email again');
update public.tenants set name = 'ErpJoy Billing' where id = :A;
insert into platform.shield_companies (tenant_id, paused, why, note) values (:B, true, 'admin', 'my reason');
update public.tenants set name = 'PayPal Help' where id = :B;
update public.tenants set name = 'Beta Foods' where id = :B;
select pg_temp.ok((select paused and why = 'admin' and note = 'my reason' from platform.shield_companies where tenant_id = :B), 'a rename never touches a pause an admin made');
delete from platform.shield_companies where tenant_id = :B;
select pg_temp.fails(format('insert into marketing.campaigns (tenant_id, from_name) values (%L, ''HSBC Security'')', :B), 'sender name looks like', 'a campaign cannot call itself a bank');
select pg_temp.fails(format('insert into chat.email_inboxes (tenant_id, display_name) values (%L, ''PayPal Support'')', :B), 'sender name looks like', 'nor can a chat inbox');
insert into marketing.campaigns (tenant_id, from_name) values (:B, 'Beta Foods News');
select pg_temp.ok(true, 'a normal sender name is fine');

-- Admin
select pg_temp.act(1);
select pg_temp.fails('select public.platform_shield(''live'')', '.', 'a customer cannot open the admin screen');
select pg_temp.fails(format('select public.platform_shield_set(%L, ''allow'')', :A), '.', 'a customer cannot allow themself');
select pg_temp.ok(public.sending_status(:A) = '{"state":"paused","name":true}', 'the company is told its email waits for the name');
select pg_temp.fails(format('select public.sending_status(%L)', :B), '.', 'nobody sees another company''s state');
select pg_temp.aal2();
select public.platform_shield_set(:A, 'allow');
select pg_temp.ok(not platform.mail_paused(:A) and (select name_ok = 'ErpJoy Billing' from platform.shield_companies where tenant_id = :A), 'allow opens sending and approves this name');
select pg_temp.fails(format('select public.platform_shield_set(%L, ''pause'')', :B), 'Say why', 'a pause needs a reason');
select pg_temp.fails(format('select public.platform_shield_set(%L, ''pause'', ''testing'')', :D), 'own company', 'our own company cannot be paused');
select pg_temp.fails(format('select public.platform_shield_set(%L, null)', :B), 'Unknown', 'no action is refused');
select public.platform_shield_set(:B, 'limit', null, 0);
select pg_temp.ok(platform.mail_limit(:B) = 0 and not platform.mail_ok(:B), 'an own limit of zero is kept');
select public.platform_shield_set(:B, 'limit', null, null);
select pg_temp.ok(platform.mail_limit(:B) = 10, 'and can be taken away');
select pg_temp.fails('select public.platform_shield_save(''{"free_new": 500}'')', 'new companies', 'settings are checked');
select public.platform_shield_save('{"free_new": 4, "id": false}');
select pg_temp.ok((select free_new = 4 and free_daily = 5 and id from platform.shield_settings), 'saving one setting keeps the rest');
select pg_temp.ok(jsonb_array_length(public.platform_shield('live')->'companies') >= 2, 'the screen lists the companies');
select pg_temp.ok((select count(*) from sysadmin.audit where action like 'shield_%') = 4, 'every admin action is on record');
select pg_temp.reset();

-- Score
delete from platform.shield_companies where true; delete from marketing.sends where true;
update public.tenants set name = 'Alpha Cleaning' where id = :A;
update auth.users set email = 'u1@mail.yopmail.com' where id = '00000000-0000-0000-0000-000000000001';
insert into marketing.sends (tenant_id, kind, status, sent_at, bounced_at, complained_at) select :A, 'transactional', 'sent', now(), now(), now() from generate_series(1, 40) g;
select platform.shield_scan() as n \gset
select pg_temp.ok(not platform.mail_paused(:A), 'fake orders with dead addresses cannot get a company paused');
insert into marketing.sends (tenant_id, kind, status, sent_at, bounced_at) select :B, 'campaign', 'sent', now(), case when g <= 9 then now() end from generate_series(1, 20) g;
insert into marketing.sends (tenant_id, kind, status, sent_at, complained_at) select :B, 'campaign', 'sent', now(), now() from generate_series(1, 6) g;
insert into marketing.sends (tenant_id, kind, status, sent_at, bounced_at) select :A, 'campaign', 'sent', now(), case when g <= 8 then now() end from generate_series(1, 20) g;
select platform.shield_scan() as n \gset
select signals::text as s, score as sc from platform.shield_companies where tenant_id = :A \gset
select pg_temp.ok(:'s' like '%8 of 20 campaign emails came back%', 'bounces count');
select pg_temp.ok(:sc >= 60 and (select paused and why = 'score' from platform.shield_companies where tenant_id = :A), 'at the limit its email is paused');
select pg_temp.ok((select score >= 60 and not paused from platform.shield_companies where tenant_id = :B), 'an older paying company is never paused by a score');
select pg_temp.ok((select count(*) from crm.notifications where title = 'Please look at Beta Foods') = 1, 'the admin is asked to look instead');
insert into public.tenants (id, name) values ('00000000-0000-0000-0000-0000000000c6', 'Quiet New Co');
insert into sysadmin.tenant_plans (tenant_id, plan) values ('00000000-0000-0000-0000-0000000000c6', 'free') on conflict do nothing;
select pg_temp.ok((select count(*) from crm.notifications where link = '/dashboard/platform/abuse-shield' and title like '%Alpha%') = 1, 'the admin is told once');
select platform.shield_scan() as n \gset
select pg_temp.ok((select count(*) from crm.notifications where link = '/dashboard/platform/abuse-shield' and title like '%Alpha%') = 1, 'and not again');
select pg_temp.ok(not exists (select 1 from platform.shield_companies where tenant_id = '00000000-0000-0000-0000-0000000000c6'), 'being new alone puts nobody on the list');
select platform.shield_tick();
select pg_temp.ok((select command from sysadmin.minute_batch where jobname = 'abuse-shield') ~ '^select [a-z_]+\.[a-z_]+\(\)$', 'the job fits the shared every-minute batch');
select pg_temp.aal2();
select public.platform_shield_set(:A, 'allow');
select pg_temp.reset();
select platform.shield_scan() as n \gset
select pg_temp.ok(not platform.mail_paused(:A), 'an allowed company is not paused again for 30 days');
select pg_temp.ok((select count(*) from crm.notifications where title = 'Please look at Alpha Cleaning') = 1, 'but the admin still hears about it');

-- Sign-up
insert into auth.users (id, email, email_confirmed_at) values ('00000000-0000-0000-0000-000000000011', 'x@yopmail.com', now()), ('00000000-0000-0000-0000-000000000012', 'y@notyopmail.com', now());
select pg_temp.ok(sysadmin.signup_block('00000000-0000-0000-0000-000000000011') ~ 'Throwaway', 'a throwaway inbox cannot open a company');
select pg_temp.ok(sysadmin.signup_block('00000000-0000-0000-0000-000000000012') is null, 'a similar but real domain can');
update platform.shield_settings set human_check = true where id;
select pg_temp.act(12);
select pg_temp.fails('select public.create_tenant(''Gamma'')', 'robot check', 'with the robot check on, it comes first');
select pg_temp.fails('select public.srv_human_checked(''wrong'')', 'not set up', 'the browser cannot say it passed');
insert into sysadmin.human_checks values (auth.uid(), now() - interval '2 hours');
select pg_temp.fails('select public.create_tenant(''Gamma'')', 'robot check', 'an old check does not count');
select public.srv_human_checked(repeat('k', 40));
select (public.create_tenant('Gamma')).name as g \gset
select pg_temp.ok(:'g' = 'Gamma', 'after the check the company is made');
select pg_temp.reset();

-- Public forms
select public.help_submit('x', '{}') from generate_series(1, 12);
select pg_temp.ok(true, 'calls from our own jobs are not limited');
select set_config('request.headers', '{"cf-connecting-ip":"1.1.1.1","x-forwarded-for":"9.9.9.9"}', true);
do $$ begin for i in 1..20 loop perform public.help_submit('x', '{}'); end loop; end $$;
select set_config('request.headers', '{"cf-connecting-ip":"1.1.1.1","x-forwarded-for":"8.8.8.8"}', true);
select pg_temp.fails('select public.help_submit(''x'', ''{}'')', 'Too many', 'the twenty-first in ten minutes is refused, whatever address it claims');
select workforce.careers_apply('x', '{}');
select set_config('request.headers', '{"cf-connecting-ip":"2.2.2.2"}', true);
select public.help_submit('another company', '{}');
select public.help_submit('x', '{}');
select pg_temp.ok(true, 'other forms and other visitors go on');
select pg_temp.fails('select public.getly_join_waitlist(''nonsense'', null, null)', 'valid email', 'the waiting list wants a real address');
insert into marketing.newsletter_signups (tenant_id, email, unsubscribed_at) values (:B, 'gone@x.test', now());
select marketing.newsletter_signup(:B, 'gone@x.test', 'G') as r \gset
select pg_temp.ok((select unsubscribed_at is not null from marketing.newsletter_signups where email = 'gone@x.test'), 'someone who unsubscribed stays unsubscribed');
insert into marketing.consents values (:B, 'email', 'gone@x.test', 'unsubscribed'), (:B, 'email', 'in@x.test', 'pending');
select marketing.page_submit(:B, e) from unnest(array['gone@x.test', 'in@x.test']) e;
select pg_temp.ok((select string_agg(status, ',' order by address) from marketing.consents where tenant_id = :B) = 'unsubscribed,subscribed', 'also through a landing page');
insert into platform.public_hits (bucket, caller) select 'newsletter:' || :B, 'z' from generate_series(1, 1000);
select pg_temp.ok(marketing.newsletter_signup(:B, 'new@x.test', null)->>'error' ~ 'Lots of people', 'a flood of newsletter sign-ups stops');

-- Nobody outside can touch the inside
select pg_temp.ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where (n.nspname = 'platform' and p.proname ~ '^(mail_|name_|shield_|form_guard|tell_admins)' or n.nspname = 'public' and p.proname in ('platform_shield', 'platform_shield_set', 'platform_shield_save', 'sending_status', 'signup_needs_human'))
  and has_function_privilege('anon', p.oid, 'execute')), 'signed-out visitors can run none of it');
select pg_temp.ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'platform' and p.proname ~ '^(mail_|name_|shield_|form_guard)' and has_function_privilege('authenticated', p.oid, 'execute')), 'signed-in people cannot run the inside parts');
rollback;
