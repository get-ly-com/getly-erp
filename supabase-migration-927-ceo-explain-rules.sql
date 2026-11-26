-- 927: CEO view root causes in plain words, written by rules (no AI in the ERP for now)
--
-- analytics.ceo_explain(p_tenant, p_metric) reads analytics.ceo_drivers and writes:
--   headline  one sentence on what moved the number
--   causes    up to 4 sentences, largest first, each with the amounts
--   checks    what to look at in the books (new costs with nothing before them, reversals, one big invoice)
-- The AI note storage from 926 (intelligence.alert_notes, ceo_save_note, ceo_notes) is removed: nothing uses it.

drop function if exists analytics.ceo_save_note(uuid, uuid, jsonb, text);
drop function if exists analytics.ceo_notes(uuid);
drop table if exists intelligence.alert_notes;

create or replace function analytics.ceo_explain(p_tenant uuid, p_metric text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  d jsonb := analytics.ceo_drivers(p_tenant, p_metric);
  m jsonb := d->'metrics';
  causes text[] := '{}'; checks text[] := '{}'; headline text; r jsonb;
  cost_up numeric; rev_chg numeric; tot numeric; top_amt numeric; n int := 0;
begin
  if p_metric in ('net_margin_pct','revenue_growth_pct') then
    select coalesce(sum((x->>'change')::numeric) filter (where x->>'type' = 'expense'), 0),
           coalesce(sum((x->>'change')::numeric) filter (where x->>'type' = 'revenue'), 0)
      into cost_up, rev_chg from jsonb_array_elements(d->'accounts') x;
    headline := case
      when p_metric = 'revenue_growth_pct' then 'Sales moved by '||intelligence.fmt(rev_chg)||' against the 30 days before.'
      when cost_up > 0 and rev_chg >= 0 then 'Costs rose by '||intelligence.fmt(cost_up)||' while sales rose by only '||intelligence.fmt(rev_chg)||'.'
      when cost_up > 0 then 'Costs rose by '||intelligence.fmt(cost_up)||' and sales fell by '||intelligence.fmt(abs(rev_chg))||'.'
      else 'Sales fell by '||intelligence.fmt(abs(rev_chg))||' against the 30 days before.' end;
    for r in select x from jsonb_array_elements(d->'accounts') x
             where (p_metric = 'net_margin_pct' and ((x->>'type' = 'expense' and (x->>'change')::numeric > 0) or (x->>'type' = 'revenue' and (x->>'change')::numeric < 0)))
                or (p_metric = 'revenue_growth_pct' and x->>'type' = 'revenue')
             order by abs((x->>'change')::numeric) desc limit 3 loop
      causes := array_append(causes, r->>'account'||' '||case when (r->>'change')::numeric > 0 then 'rose' else 'fell' end||' by '
        ||intelligence.fmt(abs((r->>'change')::numeric))||' (from '||intelligence.fmt((r->>'before')::numeric)||' to '||intelligence.fmt((r->>'now')::numeric)||').');
    end loop;
    for r in select x from jsonb_array_elements(d->'customers') x order by (x->>'change')::numeric asc limit 2 loop
      if (r->>'change')::numeric < 0 then
        causes := array_append(causes, r->>'customer'||' bought '||intelligence.fmt(abs((r->>'change')::numeric))||' less ('
          ||intelligence.fmt((r->>'before')::numeric)||' before, '||intelligence.fmt((r->>'now')::numeric)||' now).');
      end if;
    end loop;
    -- Things that usually mean a booking, not the business
    for r in select x from jsonb_array_elements(d->'accounts') x
             where x->>'type' = 'expense' and (x->>'before')::numeric = 0 and (x->>'now')::numeric > 1000 order by (x->>'now')::numeric desc limit 2 loop
      checks := array_append(checks, r->>'account'||' is new this month ('||intelligence.fmt((r->>'now')::numeric)||', nothing in the 30 days before). If it is a catch-up or a one-off, the margin will recover by itself; if it is monthly from now on, it needs a plan.');
    end loop;
    for r in select x from jsonb_array_elements(d->'accounts') x where x->>'type' = 'expense' and (x->>'now')::numeric < 0 limit 1 loop
      checks := array_append(checks, r->>'account'||' is negative this month ('||intelligence.fmt((r->>'now')::numeric)||'). That is usually a reversal or a correction; check the entries.');
    end loop;

  elsif p_metric in ('ar_overdue_pct','dso_days') then
    select coalesce(sum((x->>'amount')::numeric),0), coalesce(max((x->>'amount')::numeric),0), count(*)
      into tot, top_amt, n from jsonb_array_elements(d->'overdue_invoices') x;
    headline := intelligence.fmt(tot)||' is overdue across '||n||' invoice'||case when n = 1 then '' else 's' end||'.';
    for r in select x from jsonb_array_elements(d->'overdue_invoices') x order by (x->>'amount')::numeric desc limit 3 loop
      causes := array_append(causes, coalesce('Invoice '||(r->>'invoice')||' to ', '')||(r->>'customer')||': '||intelligence.fmt((r->>'amount')::numeric)
        ||', '||(r->>'days_late')||' days late.');
    end loop;
    if tot > 0 and top_amt / tot >= 0.5 then
      checks := array_append(checks, 'One invoice is '||intelligence.fmt(top_amt/tot*100)||'% of everything overdue. Collecting it fixes most of this alert; ask whether anything is disputed.');
    end if;

  elsif p_metric = 'cash_runway_months' then
    select coalesce(sum((x->>'amount')::numeric),0) into tot from jsonb_array_elements(coalesce(d->'cash_out_90d','[]')) x;
    headline := 'Cash covers '||coalesce(m->>'cash_runway_months','?')||' months; '||intelligence.fmt(tot)||' went out in the last 90 days.';
    for r in select x from jsonb_array_elements(coalesce(d->'cash_out_90d','[]')) x order by (x->>'amount')::numeric desc limit 3 loop
      causes := array_append(causes, r->>'account'||' took '||intelligence.fmt((r->>'amount')::numeric)
        ||case when tot > 0 then ' ('||intelligence.fmt((r->>'amount')::numeric/tot*100)||'% of cash out)' else '' end||'.');
    end loop;
    select coalesce(sum((x->>'amount')::numeric),0) into top_amt from jsonb_array_elements(d->'overdue_invoices') x;
    if top_amt > 0 then
      checks := array_append(checks, intelligence.fmt(top_amt)||' sits in overdue invoices. Collecting it adds about '
        ||intelligence.fmt(top_amt / nullif((m->>'monthly_burn')::numeric,0), 1)||' months of runway.');
    end if;

  elsif p_metric = 'top_customer_share_pct' then
    headline := 'Your biggest customer is '||coalesce(m->>'top_customer_share_pct','?')||'% of the last 12 months'' sales.';
    for r in select x from jsonb_array_elements(d->'customers') x order by (x->>'now')::numeric desc limit 2 loop
      causes := array_append(causes, r->>'customer'||' bought '||intelligence.fmt((r->>'now')::numeric)||' in the last 30 days ('
        ||intelligence.fmt((r->>'before')::numeric)||' in the 30 before).');
    end loop;
  else
    headline := 'No breakdown for this number yet.';
  end if;

  return jsonb_build_object('metric', p_metric, 'headline', headline, 'causes', to_jsonb(causes), 'checks', to_jsonb(checks), 'drivers', d - 'metrics');
end $$;

revoke all on function analytics.ceo_explain(uuid, text) from public, anon;
grant execute on function analytics.ceo_explain(uuid, text) to authenticated;

-- 927b (applied): analytics.ceo_drivers cash-out query ordered by sum(...) instead of column 2 (already folded into 926 file).
-- 927c (applied): runway explanation adds an accrual check, patched into ceo_explain just before the
-- top_customer_share_pct branch:
--   if monthly_burn > 0 and cash_out_90d / 3 < 0.5 * monthly_burn then
--     'Only X a month actually left the bank, against Y a month of costs booked. Much of the cost is not paid yet
--      (accrued payroll, unpaid bills). Measured on real cash out, runway is about Z months, but those unpaid costs are still owed.'
