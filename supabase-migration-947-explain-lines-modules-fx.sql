-- 947 (applied 2026-11-21): Why? round 3
--   1 Target lines for problem counts (late, overdue, failed, pending, out of stock ... should be zero) and for money problems
--     judged as a share of a month's sales (overdue, written off, shrinkage, near-expiry, unbilled). 851 of 1,293 industry
--     KPI uses now have a line (was 656); the rest are volumes and revenue, judged on direction.
--   2 Every module has something to say: activity in its own tables (30 days against the 30 before), team invites,
--     two-step sign-in, refused access attempts, API keys, webhooks; and a note for modules with no records yet.
--   4 Books kept in another currency are converted to the country's currency at a daily reference rate
--     (explain.fx_reference, open feed from exchangerate-api.com via pg_net, crons explain-fx-request/-store) before the
--     sales-tax registration check and the corporate-tax set-aside.
--   5 Corporate-tax line shows the actual loss; Accounting/Tax/CEO flag journal entries dated in the future.
-- Applied as patches on the live functions (pg_get_functiondef + replace), in this order.

-- 1 ---------------------------------------------------------------------------------------------------------------
alter table explain.thresholds add column if not exists relative_to text;
do $do$
declare d text;
begin
  d := pg_get_functiondef('explain.measure(uuid,text,jsonb,numeric)'::regprocedure);
  d := replace(d, $r$hib boolean; delta numeric; better boolean; a record;$r$, $r$hib boolean; delta numeric; better boolean; a record; ref numeric; rv numeric; rel_done boolean := false;$r$);
  d := replace(d, $r$  if th.id is not null then
    if th.hib is not null then hib := th.hib; end if;$r$,
    $r$  -- Money problems are judged against a month of the company's own sales, not a fixed amount
  if th.id is not null and th.relative_to = 'month_sales' then
    ref := coalesce(core.kpi_run(p_tenant, 'kpi_sales_per_day'), 0) * 30;
    if ref > 0 then
      rv := v / ref * 100;
      v_status := case when rv <= th.good then 'good' when rv >= th.act then 'act' else 'watch' end;
      why := array_append(why, 'That is ' || explain.num(rv, 'percent') || ' of a month''s sales (' || explain.num(ref, 'money', cur) || '). '
        || case v_status when 'good' then 'The usual line is ' || explain.num(th.good, 'percent') || ' or less, so it is fine'
                         when 'watch' then 'That is between the target (' || explain.num(th.good, 'percent') || ') and the warning line (' || explain.num(th.act, 'percent') || ')'
                         else 'That is past the warning line of ' || explain.num(th.act, 'percent') end
        || ' (' || th.basis || ').');
      rel_done := true;
    end if;
    th.id := null;
  end if;

  if th.id is not null then
    if th.hib is not null then hib := th.hib; end if;$r$);
  d := replace(d, $r$      if th.id is null then
        v_status :=$r$, $r$      if th.id is null and not rel_done then
        v_status :=$r$);
  d := replace(d, $r$  elsif th.id is null then
    why := array_append(why, 'There is no fixed target$r$, $r$  elsif th.id is null and not rel_done then
    why := array_append(why, 'There is no fixed target$r$);
  execute d;
end $do$;
insert into explain.thresholds (pattern, unit, sector, good, act, priority, basis, hib, relative_to) values
 ('overdue|late\M|failed|failures|breach|missed|deviation|incident|outage|qc hold|out of stock|below reorder|at or below reorder|slow movers|waiting|pending|unpaid|unclaimed|suspended|over driving|open claims|claims open|open hse|warranty claims|repairs open|overdue returns|beds waiting|crates outstanding|unbilled readings|past grace', 'count', null, 0, 5, 8, 'problems like this should be at zero', false, null),
 ('more than 60 days overdue|receivables_over_60', 'money', null, 2, 10, 14, 'credit-control practice', false, 'month_sales'),
 ('overdue|arrears|overdue instalments|owed by families', 'money', null, 10, 30, 12, 'credit-control practice', false, 'month_sales'),
 ('written off|write.?off', 'money', null, 0.5, 2, 12, 'bad-debt norms', false, 'month_sales'),
 ('shrinkage|till differences', 'money', null, 0.5, 2, 12, 'retail loss-prevention norms', false, 'month_sales'),
 ('near-expiry|production waste', 'money', null, 1, 5, 12, 'stock and waste norms', false, 'month_sales'),
 ('unbilled work|unbilled', 'money', null, 10, 30, 12, 'bill work within the month', false, 'month_sales');

-- 4 ---------------------------------------------------------------------------------------------------------------
create table if not exists explain.fx_reference (currency text primary key, per_usd numeric not null, as_of date not null, source text not null);
create or replace function explain.fx_request() returns bigint language sql security definer set search_path = '' as $$
  select net.http_get('https://open.er-api.com/v6/latest/USD', timeout_milliseconds => 20000)
$$;
create or replace function explain.fx_store() returns int language plpgsql security definer set search_path = '' as $$
declare r record; n int := 0;
begin
  select id, content::jsonb j into r from net._http_response
   where status_code = 200 and content like '%"result":"success"%' and content like '%"base_code":"USD"%' order by id desc limit 1;
  if r.id is null then return 0; end if;
  insert into explain.fx_reference (currency, per_usd, as_of, source)
  select key, value::numeric, coalesce(to_timestamp((r.j->>'time_last_update_unix')::bigint)::date, current_date), 'exchangerate-api.com open feed'
    from jsonb_each_text(r.j->'rates') where value ~ '^[0-9.]+$'
  on conflict (currency) do update set per_usd = excluded.per_usd, as_of = excluded.as_of, source = excluded.source;
  get diagnostics n = row_count;
  return n;
end $$;
create or replace function explain.fx_factor(p_from text, p_to text) returns numeric language sql stable security definer set search_path = '' as $$
  select t.per_usd / nullif(f.per_usd, 0) from explain.fx_reference f, explain.fx_reference t where f.currency = upper(p_from) and t.currency = upper(p_to)
$$;
revoke all on function explain.fx_request() from public, anon, authenticated;
revoke all on function explain.fx_store() from public, anon, authenticated;
revoke all on function explain.fx_factor(text, text) from public, anon, authenticated;
select cron.unschedule(jobname) from cron.job where jobname in ('explain-fx-request', 'explain-fx-store');
select cron.schedule('explain-fx-request', '10 2 * * *', 'select explain.fx_request()');
select cron.schedule('explain-fx-store', '20 2 * * *', 'select explain.fx_store()');
select explain.fx_request();  -- the 02:20 job stores it; run select explain.fx_store() a few seconds later by hand on a fresh database

-- 4 + 5: country checks -------------------------------------------------------------------------------------------
do $do$
declare d text;
begin
  d := pg_get_functiondef('explain.country(uuid,text,jsonb)'::regprocedure);
  d := replace(d, $r$same_cur boolean := coalesce(c->>'currency' = c->>'local_currency', true);$r$,
                  $r$same_cur boolean := coalesce(c->>'currency' = c->>'local_currency', true);
  fxf numeric; fx_note text := ''; fut int;$r$);
  d := replace(d, $r$  if p_module = any(tax_mods || sales_mods) then$r$,
    $r$  -- books kept in another currency: convert to the country's currency at the daily reference rate
  if not same_cur then
    fxf := explain.fx_factor(c->>'currency', c->>'local_currency');
    if fxf is not null then
      sales12 := sales12 * fxf; profit := profit * fxf; same_cur := true;
      fx_note := ' (your books are in ' || (c->>'currency') || '; converted at about 1 ' || (c->>'currency') || ' = '
        || explain.num(fxf, 'number') || ' ' || (c->>'local_currency') || ', rate of '
        || to_char((select as_of from explain.fx_reference where currency = upper(c->>'local_currency')), 'DD Mon') || ')';
      cur := c->>'local_currency';
    end if;
  end if;

  if p_module = any(tax_mods || sales_mods) then$r$);
  d := replace(d, $r$'Your sales over the last 12 months are ' || explain.num(sales12, 'money', cur) || '.$r$,
                  $r$'Your sales over the last 12 months are ' || explain.num(sales12, 'money', cur) || fx_note || '.$r$);
  d := replace(d, $r$when profit <= 0 then '. You show no profit this financial year so far, so nothing to set aside yet.'$r$,
                  $r$when profit < 0 and same_cur then '. You show a loss of ' || explain.num(abs(profit), 'money', cur) || ' this financial year so far' || fx_note || ', so there is nothing to set aside yet.'
           when profit <= 0 then '. You show no profit this financial year so far, so nothing to set aside yet.'$r$);
  d := replace(d, $r$  if p_module in ('accounting', 'tax', 'countries') and jsonb_array_length(coalesce(cp->'invoice_requirements', '[]')) > 0 then$r$,
    $r$  if p_module in ('accounting', 'tax', 'ceo') then
    select count(*) into fut from accounting.journal_entries where tenant_id = p_tenant and entry_date > current_date;
    if fut > 0 then
      out := out || jsonb_build_object('topic', 'books', 'severity', 'watch',
        'text', fut || ' journal entr' || case when fut = 1 then 'y is' else 'ies are' end || ' dated in the future (latest '
          || to_char((select max(entry_date) from accounting.journal_entries where tenant_id = p_tenant), 'DD Mon YYYY')
          || '). ' || case when fut = 1 then 'It is' else 'They are' end || ' left out of these figures until that date; check whether the dates are right.');
    end if;
  end if;
  if p_module in ('accounting', 'tax', 'countries') and jsonb_array_length(coalesce(cp->'invoice_requirements', '[]')) > 0 then$r$);
  execute d;
end $do$;

-- 2: every module has something to say -----------------------------------------------------------------------------
create or replace function explain.label_n(n bigint, label text) returns text language sql immutable set search_path = '' as $$
  select n || ' ' || case when n = 1 then regexp_replace(regexp_replace(label, 'ies(\M|$)', 'y\1'), '([^s])s(\M[^ ]*)?$', '\1\2') else label end
$$;
revoke all on function explain.label_n(bigint, text) from public, anon, authenticated;

create table if not exists explain.activity_sources (module text references explain.modules(key) on delete cascade, schema_name text, table_name text, label text, primary key (module, schema_name, table_name));
insert into explain.activity_sources values
 ('discovery','discovery','prospects','prospects'), ('discovery','discovery','contacts','prospect contacts'),
 ('discuss','discuss','messages','team messages'),
 ('social','social','posts','social posts'), ('social','social','inbox_items','social inbox messages'),
 ('marketing','marketing','campaigns','campaigns'), ('marketing','marketing','responses','form responses'), ('marketing','marketing','referrals','referrals'),
 ('marketplace','market','sellers','sellers'), ('marketplace','market','orders','marketplace orders'),
 ('partners_portal','market','partners','partners'), ('partners_portal','market','partner_lead_updates','partner lead updates'),
 ('partners','market','partners','partners'), ('partners','market','commissions','partner commissions'),
 ('school','learning','school_applications','school applications'), ('school','learning','school_fee_bills','fee bills'), ('school','learning','school_behaviour','behaviour notes'),
 ('audit','grc','audit_findings','audit findings'), ('audit','grc','audits','audits'),
 ('compliance','grc','control_tests','control tests'), ('compliance','grc','dsar_requests','data requests'), ('compliance','grc','policies','policies'),
 ('governance','grc','risks','risks'), ('governance','grc','incidents','incidents'), ('governance','grc','board_actions','board actions'),
 ('integrations','integrations','deliveries','webhook deliveries'),
 ('access','access','requests','access requests'), ('access','access','reviews','access reviews'),
 ('docs','docs','documents','documents'), ('docs','docs','sign_requests','signature requests'),
 ('contracts','docs','sign_requests','signature requests')
on conflict do nothing;

create or replace function explain.module_facts(p_tenant uuid, p_module text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s record; n30 bigint; nprev bigint; out jsonb := '[]'; n bigint; m bigint; x bigint;
begin
  for s in select * from explain.activity_sources where module = p_module loop
    begin
      execute format('select count(*) filter (where created_at > now() - interval ''30 days''), count(*) filter (where created_at <= now() - interval ''30 days'' and created_at > now() - interval ''60 days'') from %I.%I where tenant_id = $1', s.schema_name, s.table_name)
        into n30, nprev using p_tenant;
      if n30 = 0 and nprev = 0 then continue; end if;
      out := out || jsonb_build_object('severity',
          case when n30 = 0 or (nprev >= 4 and n30 < nprev * 0.5) then 'watch' else 'info' end,
        'text', case when n30 = 0 then 'No new ' || s.label || ' in the last 30 days (' || nprev || ' in the 30 before). Check whether this work has stopped or moved elsewhere.'
                     else explain.label_n(n30, 'new ' || s.label) || ' in the last 30 days, against ' || nprev || ' in the 30 before'
                       || case when nprev >= 4 and n30 < nprev * 0.5 then ' (down ' || round((1 - n30::numeric / nprev) * 100) || '%). Find out what changed.'
                               when nprev > 0 and n30 > nprev * 1.5 then ' (up ' || round((n30::numeric / nprev - 1) * 100) || '%).'
                               else '.' end end);
    exception when others then null;
    end;
  end loop;

  if p_module in ('team', 'security', 'access') then
    begin
      select count(*) into n from public.tenant_invites where tenant_id = p_tenant and accepted_at is null and expires_at < now();
      select count(*) into m from public.tenant_invites where tenant_id = p_tenant and accepted_at is null and expires_at >= now() and created_at < now() - interval '7 days';
      if n > 0 then out := out || jsonb_build_object('severity', 'watch', 'text', n || ' invite' || case when n = 1 then '' else 's' end || ' expired without being accepted. Resend or remove ' || case when n = 1 then 'it' else 'them' end || '.'); end if;
      if m > 0 then out := out || jsonb_build_object('severity', 'info', 'text', m || ' invite' || case when m = 1 then ' has' else 's have' end || ' waited more than a week. A quick reminder usually gets them in.'); end if;
    exception when others then null; end;
    begin
      select count(*), count(*) filter (where not exists (select 1 from auth.mfa_factors f where f.user_id = tm.user_id and f.status = 'verified')),
             count(*) filter (where tm.role in ('owner', 'admin') and not exists (select 1 from auth.mfa_factors f where f.user_id = tm.user_id and f.status = 'verified'))
        into m, n, x from public.tenant_members tm where tm.tenant_id = p_tenant;
      if n > 0 then
        out := out || jsonb_build_object('severity', case when x > 0 then 'act' else 'watch' end,
          'text', n || ' of ' || m || ' people sign in without two-step sign-in' || case when x > 0 then ', including ' || x || ' owner' || case when x = 1 then '' else 's' end || ' or admin' || case when x = 1 then '' else 's' end || '. Turn it on for them first: they can see and change everything.' else '. Ask them to add it under their account settings.' end);
      elsif m > 0 then
        out := out || jsonb_build_object('severity', 'good', 'text', 'Everyone (' || m || ') uses two-step sign-in.');
      end if;
      select count(*) into n from access.events where tenant_id = p_tenant and created_at > now() - interval '7 days' and kind ~* 'den';
      if n > 0 then out := out || jsonb_build_object('severity', case when n >= 20 then 'watch' else 'info' end,
        'text', n || ' attempt' || case when n = 1 then ' was' else 's were' end || ' refused by access rules in the last 7 days. Many refusals from one person usually means their role is missing a permission they need.'); end if;
    exception when others then null; end;
  end if;

  if p_module in ('developer_api', 'integrations') then
    begin
      select count(*) filter (where revoked_at is null and (expires_at is null or expires_at > now())),
             count(*) filter (where revoked_at is null and (expires_at is null or expires_at > now()) and coalesce(last_used_at, created_at) < now() - interval '90 days'),
             count(*) filter (where revoked_at is null and expires_at is null)
        into m, n, x from integrations.api_keys where tenant_id = p_tenant;
      if m > 0 then out := out || jsonb_build_object('severity', 'info', 'text', m || ' API key' || case when m = 1 then ' is' else 's are' end || ' active.'); end if;
      if n > 0 then out := out || jsonb_build_object('severity', 'watch', 'text', n || ' active API key' || case when n = 1 then ' has' else 's have' end || ' not been used for 90 days. Revoke unused keys: each one is a way in.'); end if;
      if x > 0 then out := out || jsonb_build_object('severity', 'info', 'text', x || ' key' || case when x = 1 then ' has' else 's have' end || ' no expiry date. Give keys an end date and replace them yearly.'); end if;
      select count(*) filter (where enabled = false or disabled_at is not null), count(*) filter (where failures_in_row >= 3) into n, x from integrations.webhooks where tenant_id = p_tenant;
      if n > 0 then out := out || jsonb_build_object('severity', 'act', 'text', n || ' webhook' || case when n = 1 then ' is' else 's are' end || ' switched off, so the systems behind ' || case when n = 1 then 'it' else 'them' end || ' are not getting updates.'); end if;
      if x > 0 then out := out || jsonb_build_object('severity', 'watch', 'text', x || ' webhook' || case when x = 1 then ' has' else 's have' end || ' failed 3 or more times in a row. Check the receiving address.'); end if;
      select count(*) filter (where status ~* 'fail|error|dead'), count(*) into n, m from integrations.deliveries where tenant_id = p_tenant and created_at > now() - interval '7 days';
      if n > 0 then out := out || jsonb_build_object('severity', case when n::numeric / greatest(m, 1) >= 0.1 then 'watch' else 'info' end, 'text', n || ' of ' || m || ' webhook deliveries failed in the last 7 days.'); end if;
    exception when others then null; end;
  end if;

  if jsonb_array_length(out) = 0 then
    out := out || coalesce((select jsonb_build_array(jsonb_build_object('severity', 'info', 'text', t)) from (values
      ('assistant', 'The Assistant uses AI, which is off unless your company turns it on in Settings, AI (your own key, or Get-ly AI). Every other screen explains itself with fixed rules through this Why? button.'),
      ('developer_api', 'No API keys yet. Once you create one, this shows active keys, unused keys and keys without an end date.'),
      ('integrations', 'No webhooks or connections yet. Once you add one, this shows switched-off webhooks and failed deliveries.'),
      ('discovery', 'No prospects yet. Once you start finding them, this shows how many new prospects and contacts came in each month.'),
      ('import', 'Nothing has been imported yet. Imports land in the module they belong to (customers in CRM, invoices in Accounting), and that module explains them.'),
      ('mobile', 'This page installs the mobile app. Everything the app shows is explained on the matching module here.')
    ) v(k, t) where k = p_module),
      jsonb_build_array(jsonb_build_object('severity', 'info', 'text',
        'Nothing has been recorded here yet. As soon as this module has records, this panel judges its numbers against targets for your industry, compares each month with the one before and flags anything late.')));
  end if;
  return out;
end $$;
revoke all on function explain.module_facts(uuid, text) from public, anon, authenticated;

do $do$
declare d text;
begin
  d := pg_get_functiondef('explain.build(uuid,text)'::regprocedure);
  d := replace(d, $r$  due := explain.overdue_items(p_tenant, p_module);$r$,
                  $r$  due := explain.overdue_items(p_tenant, p_module);
  extra := extra || explain.module_facts(p_tenant, p_module);$r$);
  d := replace(d, $r$  n_watch := n_watch + (select count(*) from jsonb_array_elements(country) y where y->>'severity' = 'watch');$r$,
                  $r$  n_watch := n_watch + (select count(*) from jsonb_array_elements(country) y where y->>'severity' = 'watch')
                       + (select count(*) from jsonb_array_elements(extra) y where y->>'severity' = 'watch');
  n_act := n_act + (select count(*) from jsonb_array_elements(extra) y where y->>'severity' = 'act');$r$);
  execute d;
end $do$;
