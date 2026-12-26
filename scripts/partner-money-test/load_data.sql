-- 5,000 partners in 40 countries (a third in GB), 20,000 open and 30,000 finished leads, 30,000 deals, 60,000 commission lines
select set_config('test.user', '00000000-0000-0000-0000-00000000000a', false), set_config('test.aal', 'aal2', false);
insert into auth.users (id, email) values ('00000000-0000-0000-0000-00000000000a', 'admin@test.local'); insert into sysadmin.admins values ('00000000-0000-0000-0000-00000000000a');
create table public.timing (step text, how text, ms numeric);
create function public.timed(p_how text, p_step text, p_sql text) returns void language plpgsql as $$ declare t timestamptz := clock_timestamp(); begin execute p_sql; insert into public.timing values (p_step, p_how, round(extract(epoch from clock_timestamp() - t) * 1000)); end $$;
alter table distribution.distributors disable trigger user;
insert into distribution.distributors (company_name, email, home_country, status, tier, ref_code, last_activity_at, welcomed_at, trained_at, tier_locked)
  select 'Partner ' || i, 'p' || i || '@test.local', c, 'active', (array['referral','referral','referral','silver','gold'])[1 + i % 5], lpad(i::text, 8, '0'), now(), now() - interval '4 days', now(), true
  from (select i, case when i % 3 = 0 then 'GB' else chr(65 + i % 8) || chr(65 + i % 5) end c from generate_series(1, 5000) i) x;
alter table distribution.distributors enable trigger user;
insert into distribution.territories (distributor_id, country) select id, home_country from distribution.distributors;
insert into distribution.agreement_versions (body, published_at) values (repeat('x', 300), now());
insert into distribution.agreements (distributor_id, version, signed_name, signed_by, tier, commission_pct, recurring_pct) select id, 1, 'Someone', gen_random_uuid(), tier, 10, 0 from distribution.distributors;
insert into vault.secrets (name, secret) select 'partner_payout_' || id, email from distribution.distributors;
insert into distribution.payout_details (distributor_id, method, account_name, hint, secret_id, changed_at) select d.id, 'wise', d.company_name, 'x', s.id, now() - interval '9 days' from distribution.distributors d join vault.secrets s on s.name = 'partner_payout_' || d.id;
create temp table p as select id, home_country, row_number() over (order by ref_code) n from distribution.distributors;
insert into distribution.leads (company_name, country, distributor_id, status, routed_at) select 'Lead ' || i, p.home_country, p.id, case when i % 5 < 2 then 'accepted' else 'lost' end, now() from generate_series(1, 50000) i join p on p.n = 1 + i % 5000;
insert into distribution.deals (distributor_id, customer_name, country, stage, closed_at) select p.id, 'Deal ' || i, p.home_country, (array['won','lost','demo'])[1 + i % 3], now() from generate_series(1, 30000) i join p on p.n = 1 + i % 5000;
insert into distribution.commissions (distributor_id, deal_id, kind, period, amount, invoice, currency, paid_amount, rate_pct, payable_at, status)
  select d.distributor_id, d.id, 'first_year', current_date - k, 10, 'in_' || d.id || k, 'USD', 100, 10, now() - interval '1 day', case when k < 4 then 'accrued' else 'paid' end from (select * from distribution.deals where stage = 'won') d, generate_series(1, 6) k;
insert into distribution.leads (company_name, country) select 'New ' || i, 'GB' from generate_series(1, 50) i;
analyze;
-- Timed and undone, so both ways start from the same place. The time itself is kept.
create function public.try_out(p_how text, p_step text, p_sql text) returns void language plpgsql as $$ declare t timestamptz := clock_timestamp(); v numeric; begin
  begin execute p_sql; v := round(extract(epoch from clock_timestamp() - t) * 1000); raise exception 'undo'; exception when others then if sqlerrm <> 'undo' then raise; end if; end;
  insert into public.timing values (p_step, p_how, v); end $$;
select public.try_out('before', 'share out 50 leads', 'select distribution._run_leads()');
select public.try_out('before', 'make the payouts', 'select distribution.admin_build_payouts()');
select public.try_out('before', 'open the admin page', 'select distribution.admin_overview(), distribution.admin_partner_work()');
