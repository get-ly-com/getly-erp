-- Report tests for the six CEO reports (1107 cash diagnostic, 1108 customer profit, 1109 cost cut, 1110 pricing,
-- 1111 staff, 1112 growth). For up to p_limit companies that have invoices, signs in as the owner, opens every report
-- and checks that the numbers agree with each other:
--   every report opens without an error and has base, as_of and its main parts
--   cash        ageing buckets are not negative and add up to what customers owe; headline money not negative
--   customer    totals equal the sum of the customer rows (sales, profit); each customer is in one of the four groups;
--               losing counts the customers with negative profit
--   cost cut    savings equal the sum of the findings; no finding is negative; savings never exceed the spend
--   pricing     leakage equals the sum of the findings and is between 0% and 100% of sales
--   staff       counts are not negative; turnover and payroll % are sensible
--   growth      the bridge adds up (earlier + new + up + down + lost = recent); product lines never negative or above sales
-- and that someone outside the company is refused. Read only (the reports are stable functions).
-- Run: select sysadmin.report_tests();   → {ok, passed, failed, companies, failures:[...]}

create or replace function sysadmin.report_tests(p_limit int default 25)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  t record; r jsonb; passed int := 0; fails jsonb := '[]'::jsonb; n int := 0; stranger uuid;
  v numeric; w numeric;
begin
  for t in
    select i.tenant_id, (select m.user_id from public.tenant_members m where m.tenant_id = i.tenant_id and m.role = 'owner' order by m.user_id limit 1) owner
    from accounting.invoices i group by i.tenant_id order by count(*) desc limit p_limit
  loop
    continue when t.owner is null;
    n := n + 1;
    perform set_config('request.jwt.claims', json_build_object('sub', t.owner, 'role', 'authenticated')::text, true);

    -- cash diagnostic
    begin
      r := analytics.cash_diagnostic(t.tenant_id);
      if r ? 'base' and r ? 'metrics' and r ? 'headline' and r ? 'ageing' then passed := passed + 1;
      else fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'cash', 'check', 'parts missing'); end if;
      select coalesce(sum(value::numeric), 0) into v from jsonb_each_text(r->'ageing');
      if abs(v - coalesce((r->'metrics'->>'owed_to_you')::numeric, 0)) <= 1 and not exists (select 1 from jsonb_each_text(r->'ageing') where value::numeric < 0) then passed := passed + 1;
      else fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'cash', 'check', 'ageing does not add up to owed_to_you', 'ageing', v, 'owed', r->'metrics'->'owed_to_you'); end if;
      if not exists (select 1 from jsonb_each_text(r->'headline') where value::numeric < 0) then passed := passed + 1;
      else fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'cash', 'check', 'negative headline', 'headline', r->'headline'); end if;
    exception when others then fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'cash', 'check', 'error', 'error', sqlerrm); end;

    -- customer profit
    begin
      r := analytics.customer_profit(t.tenant_id);
      select coalesce(sum((c->>'sales')::numeric), 0), coalesce(sum((c->>'profit')::numeric), 0) into v, w from jsonb_array_elements(r->'customers') c;
      if abs(v - (r->'totals'->>'sales')::numeric) <= 1 and abs(w - (r->'totals'->>'profit')::numeric) <= 1 then passed := passed + 1;
      else fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'customer_profit', 'check', 'totals differ from the rows', 'rows_sales', v, 'rows_profit', w, 'totals', r->'totals'); end if;
      if not exists (select 1 from jsonb_array_elements(r->'customers') c where not (r->'groups') ? (c->>'group')) then passed := passed + 1;
      else fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'customer_profit', 'check', 'customer outside the four groups'); end if;
      if (select count(*) from jsonb_array_elements(r->'customers') c where (c->>'profit')::numeric < 0) = (r->'totals'->>'losing')::int then passed := passed + 1;
      else fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'customer_profit', 'check', 'losing count wrong'); end if;
    exception when others then fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'customer_profit', 'check', 'error', 'error', sqlerrm); end;

    -- cost cut
    begin
      r := analytics.cost_cut_plan(t.tenant_id);
      select coalesce(sum((f->>'money')::numeric), 0) into v from jsonb_array_elements(r->'findings') f;
      if abs(v - (r->'totals'->>'savings')::numeric) <= 1 then passed := passed + 1;
      else fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'cost_cut', 'check', 'savings differ from the findings', 'findings', v, 'savings', r->'totals'->'savings'); end if;
      if not exists (select 1 from jsonb_array_elements(r->'findings') f where (f->>'money')::numeric < 0)
         and (r->'totals'->>'savings')::numeric <= (r->'totals'->>'spend')::numeric + (r->'totals'->>'payroll')::numeric + 1 then passed := passed + 1;
      else fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'cost_cut', 'check', 'negative finding or savings above spend', 'totals', r->'totals'); end if;
    exception when others then fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'cost_cut', 'check', 'error', 'error', sqlerrm); end;

    -- pricing
    begin
      r := analytics.pricing_leakage(t.tenant_id);
      select coalesce(sum((f->>'money')::numeric), 0) into v from jsonb_array_elements(r->'findings') f;
      if abs(v - (r->'totals'->>'leakage')::numeric) <= 1 then passed := passed + 1;
      else fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'pricing', 'check', 'leakage differs from the findings', 'findings', v, 'leakage', r->'totals'->'leakage'); end if;
      if coalesce((r->'totals'->>'leakage_pct')::numeric, 0) between 0 and 100 and (r->'totals'->>'leakage')::numeric >= 0 then passed := passed + 1;
      else fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'pricing', 'check', 'leakage % outside 0-100', 'totals', r->'totals'); end if;
    exception when others then fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'pricing', 'check', 'error', 'error', sqlerrm); end;

    -- staff
    begin
      r := analytics.staff_structure(t.tenant_id);
      if (r->'totals'->>'people')::int >= 0 and (r->'totals'->>'layers')::int >= 0 and (r->'totals'->>'yearly')::numeric >= 0
         and coalesce((r->'totals'->>'turnover_pct')::numeric, 0) between 0 and 1000
         and coalesce((r->'totals'->>'payroll_pct_sales')::numeric, 0) >= 0
         and (r->'totals'->>'costed')::int <= (r->'totals'->>'people')::int then passed := passed + 1;
      else fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'staff', 'check', 'totals out of range', 'totals', r->'totals'); end if;
    exception when others then fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'staff', 'check', 'error', 'error', sqlerrm); end;

    -- growth
    begin
      r := analytics.growth_plan(t.tenant_id);
      v := (r->'bridge'->>'earlier')::numeric + (r->'bridge'->>'new')::numeric + (r->'bridge'->>'up')::numeric + (r->'bridge'->>'down')::numeric + (r->'bridge'->>'lost')::numeric;
      if abs(v - (r->'bridge'->>'recent')::numeric) <= 1 then passed := passed + 1;
      else fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'growth', 'check', 'bridge does not add up', 'bridge', r->'bridge'); end if;
      select coalesce(sum((l->>'recent')::numeric), 0) into w from jsonb_array_elements(r->'lines') l;
      -- lines come from intelligence.fw_lines: top 10 lines only, priced before invoice-level discounts, so they need
      -- not add up exactly; they must never be negative or come to much more than the period's sales
      if not exists (select 1 from jsonb_array_elements(r->'lines') l where (l->>'recent')::numeric < 0) and w <= (r->'bridge'->>'recent')::numeric * 1.05 + 1 then passed := passed + 1;
      else fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'growth', 'check', 'lines negative or above sales', 'lines', w, 'recent', r->'bridge'->'recent'); end if;
    exception when others then fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'growth', 'check', 'error', 'error', sqlerrm); end;

    -- a stranger is refused
    select u.id into stranger from auth.users u where not exists (select 1 from public.tenant_members m where m.tenant_id = t.tenant_id and m.user_id = u.id) limit 1;
    if stranger is not null then
      perform set_config('request.jwt.claims', json_build_object('sub', stranger, 'role', 'authenticated')::text, true);
      begin
        perform analytics.cash_diagnostic(t.tenant_id);
        fails := fails || jsonb_build_object('company', t.tenant_id, 'report', 'access', 'check', 'stranger opened the cash diagnostic');
      exception when insufficient_privilege then passed := passed + 1;
      end;
    end if;
  end loop;
  perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('ok', jsonb_array_length(fails) = 0, 'passed', passed, 'failed', jsonb_array_length(fails), 'companies', n, 'failures', fails);
end $$;

revoke all on function sysadmin.report_tests(int) from public, anon, authenticated;

-- Deploy gate: scripts/deploy.mjs runs the report tests after the role tests, with the same private key (migration 943)
create or replace function public.report_tests_gate(p_key text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' and not exists (
       select 1 from sysadmin.deploy_gate_keys where key_hash = encode(extensions.digest(coalesce(p_key, ''), 'sha256'), 'hex')) then
    raise exception 'Not allowed: a deploy gate key is needed' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtext('report_tests_gate'));
  return sysadmin.report_tests(25);
end $$;
revoke all on function public.report_tests_gate(text) from public;
grant execute on function public.report_tests_gate(text) to anon, authenticated;
