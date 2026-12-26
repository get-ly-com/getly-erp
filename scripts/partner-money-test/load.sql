update distribution.distributors set leads_ok = true where true;
update distribution.autopilot_settings set enabled = true where true;
analyze;
select public.try_out('after', 'share out 50 leads', 'select distribution._run_leads()');
select public.try_out('after', 'make the payouts', 'select distribution.admin_build_payouts()');
select public.try_out('after', 'open the admin page', 'select distribution.admin_overview(), distribution.admin_partner_work()');
select public.try_out('after', 'needs you', 'select distribution.admin_inbox()');
select public.try_out('after', 'first page of partners', 'select distribution.admin_partners()');
select public.try_out('after', 'search partners', 'select distribution.admin_partners(''{"search":"partner 49"}'')');
select public.try_out('after', 'nightly work', 'select distribution.run_scale_daily()');
select public.try_out('after', 'one application', 'select distribution.apply(''{"company_name":"New One","email":"new@one.example","country":"GB","website":"new.example","phone":"4412345678"}'')');
select distribution.admin_build_payouts();
select public.try_out('after', 'batches page', 'select distribution.admin_batches()');
select public.timed('after', 'start a batch of 500', $$select distribution.admin_batch_start('USD', 'wise', 500, (distribution.admin_batches() #>> '{ready,0,total}')::numeric)$$);
select public.timed('after', 'bank file of 500', 'select distribution.admin_batch_file((select id from distribution.payout_batches))');
select public.timed('after', 'finish a batch of 500', 'select distribution.admin_batch_finish((select id from distribution.payout_batches))');
select public.timed('after', 'queue 5,000 emails', 'select count(distribution._email(id, ''e'' || id, ''Hi'', ''Body'')) from distribution.distributors');
select public.timed('after', 'send 400 emails', 'select distribution._send_emails()');
\o
\echo step | before ms | after ms
select step || ' | ' || coalesce(max(ms) filter (where how = 'before')::text, '-') || ' | ' || coalesce(max(ms) filter (where how = 'after')::text, '-') from public.timing group by step order by min(ctid);
-- People get an answer within 8 seconds or an error. The nightly job has no such limit.
do $$ begin if exists (select 1 from public.timing where how = 'after' and ms > case step when 'nightly work' then 30000 else 5000 end) then raise exception 'FAILED: something is too slow'; end if; end $$;
