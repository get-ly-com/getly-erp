-- 5200: Business simulator ripple ("what else changes").
-- The simulator (1631) shows profit and cash. This adds what the same scenario does to the rest of the
-- company: employer payroll costs and end-of-service, VAT, cash tied up in stock, and approval load.
-- Reads the same baseline and levers as planning.sim_run, so the two always agree. Rules only, no AI.
-- Additive only: new functions, nothing existing is changed. Undo: supabase/rollback/5200_sim_ripple_down.sql

-- Monthly set-aside for an end-of-service rule, as a share of monthly pay, read from the pack's wording:
-- "21 days ... per year" -> 21/30/12, "half month ... per year" -> 0.5/12, "one month ... per year" -> 1/12,
-- "1 week ... per year" -> 7/30/12, "6.91% of gross pay" -> 0.0691 (an accrual already stated as a share of pay).
-- Only the first (lowest-service) rate counts, and only when the text ties it to a year of service.
-- null when the wording has no per-year amount (e.g. "verify", or a fund paid by the employer).
create or replace function planning.sim_eos_share(p_rule text)
returns numeric language sql immutable set search_path to '' as $$
  select round(case
    when p_rule ~* '(\d+(\.\d+)?)\s*days?\M[^.;]*\mper year' then (substring(p_rule from '(?i)(\d+(?:\.\d+)?)\s*days?\M[^.;]*\mper year'))::numeric / 30 / 12
    when p_rule ~* '\mhalf\M[^.;]*\mmonth[^.;]*\mper year' then 0.5 / 12
    when p_rule ~* '\m(one|1|a)\s+month[^.;]*\mper year' then 1.0 / 12
    when p_rule ~* '\m(one|1|a)\s+week[^.;]*\mper year' then 7.0 / 30 / 12
    when p_rule ~* '(\d+(\.\d+)?)%\s*of\s+(gross\s+)?(pay|salary)' then (substring(p_rule from '(\d+(?:\.\d+)?)%\s*of\s+(?:gross\s+)?(?:pay|salary)'))::numeric / 100
  end, 4);
$$;

-- VAT registration limit from a pack, which stores it as a number, as {"amount": n, "currency": c}, or as text
-- such as "NAD 1,000,000 taxable supplies ... (voluntary above NAD 200,000)": the first amount is the
-- compulsory one. null when there is no amount to read.
create or replace function planning.sim_threshold(p_value jsonb)
returns numeric language sql immutable set search_path to '' as $$
  select case jsonb_typeof(p_value)
    when 'number' then (p_value #>> '{}')::numeric
    when 'object' then case when jsonb_typeof(p_value->'amount') = 'number' then (p_value->>'amount')::numeric end
    when 'string' then nullif(replace(substring(p_value #>> '{}' from '\d[\d,]*(?:\.\d+)?'), ',', ''), '')::numeric
  end;
$$;

-- Employer cost on top of gross pay: the middle value of the company's own pay runs (last 6 months).
-- Runs where employer costs are above 60% of gross are left out as not believable; 'skipped' counts them.
create or replace function planning.sim_employer_share(p_tenant uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  with x as (
    select r.employer_costs / r.gross sh
      from hr.pay_runs r
     where r.tenant_id = p_tenant and r.status in ('approved', 'paid') and r.gross > 0
       and r.period_end >= (current_date - interval '6 months'))
  select jsonb_build_object(
    'share', round((percentile_cont(0.5) within group (order by sh) filter (where sh between 0 and 0.6))::numeric, 4),
    'runs', count(*) filter (where sh between 0 and 0.6),
    'skipped', count(*) filter (where sh not between 0 and 0.6))
  from x;
$$;

create or replace function planning.sim_ripple(p_tenant uuid, p_levers jsonb default '{}'::jsonb, p_months integer default 12, p_base_months integer default 3)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  b jsonb; lv jsonb; cur text; v_exp jsonb; v_none jsonb;
  v_country text; v_pack jsonb; v_vat jsonb;
  -- payroll
  er jsonb; er_share numeric; eos_rule text; eos_share numeric; new_end numeric; hcost numeric;
  pay_extra_month numeric := 0; pay_extra_total numeric := 0; payroll jsonb;
  -- vat
  rate numeric; thr numeric; registered boolean; rev_base_year numeric; rev_end_year numeric; cross_month date;
  d_rev numeric; d_cos numeric; vat_extra numeric; vat jsonb;
  -- stock
  stock_now numeric; cos0 numeric; cos_end numeric; vol_factor numeric; stock_extra numeric; below_now int; items_n int; stock jsonb;
  -- approvals
  req_90 int; pending_now int; approvers int; heads0 numeric; heads_end numeric; load_factor numeric; per_approver_now numeric; per_approver_end numeric; approvals jsonb;
  end_cash numeric; adj_cash numeric;
begin
  perform analytics.ceo_role(p_tenant);
  if p_months is null or p_months < 6 or p_months > 24 then raise exception 'Choose between 6 and 24 months' using errcode = '22023'; end if;
  if p_base_months is null or p_base_months not in (3, 6, 12) then raise exception 'Start from the last 3, 6 or 12 months' using errcode = '22023'; end if;

  b := planning.sim_baseline(p_tenant, p_base_months);
  cur := b->>'currency';
  if (b->>'months_with_data')::int = 0 then
    return jsonb_build_object('enough_data', false, 'currency', cur);
  end if;
  lv := planning.sim_levers(b, p_levers, p_months);
  v_exp := planning.sim_core(b, lv, p_months, 1);
  v_none := planning.sim_core(b, planning.sim_levers(b, jsonb_build_object('include_hr_payroll', lv->'include_hr_payroll'), p_months), p_months, 1);

  v_country := intelligence.company_country(p_tenant);
  select cp.pack into v_pack from accounting.country_packs cp where cp.country = v_country;
  select t into v_vat from jsonb_array_elements(coalesce(v_pack->'taxes', '[]'::jsonb)) t where t->>'kind' in ('vat', 'gst') limit 1;

  -- 1. Payroll: employer costs and end-of-service for the new people (the simulator counts gross pay only)
  er := planning.sim_employer_share(p_tenant);
  er_share := coalesce((er->>'share')::numeric, 0);
  eos_rule := v_pack->'payroll'->>'end_of_service';
  eos_share := coalesce(planning.sim_eos_share(eos_rule), 0);
  hcost := (lv->>'hire_cost')::numeric;
  select coalesce(sum((e->>'new_people')::numeric * hcost * (er_share + eos_share)), 0) into pay_extra_total from jsonb_array_elements(v_exp) e;
  new_end := (v_exp->-1->>'new_people')::numeric;
  pay_extra_month := round(new_end * hcost * (er_share + eos_share), 2);
  payroll := jsonb_build_object(
    'applies', new_end > 0,
    'new_people', new_end, 'employer_share', er_share, 'employer_runs', (er->>'runs')::int,
    'eos_rule', eos_rule, 'eos_share', eos_share,
    'extra_month', pay_extra_month, 'extra_total', round(pay_extra_total, 2),
    'social_lines', coalesce(v_pack->'payroll'->'social_security', '[]'::jsonb),
    'say', case
      when new_end = 0 then 'No new people in this scenario, so payroll on-costs do not change.'
      when er_share = 0 and eos_share = 0 then format('No employer contributions found in your recent pay runs%s and no end-of-service rule in the %s pack, so the %s new people cost what their pay says.',
        case when (er->>'skipped')::int > 0 then ' (' || (er->>'skipped') || ' run(s) left out as not believable)' else '' end, coalesce(v_country, 'country'), new_end)
      else format('The %s new people cost about %s a month more than their pay once %s are added: %s over the period. The profit and cash above do not include this.',
        new_end, planning.sim_fmt(pay_extra_month, cur),
        concat_ws(' and ',
          case when er_share > 0 then format('employer contributions (%s%% of pay, from %s recent pay run(s)%s)', round(er_share * 100, 1), er->>'runs',
            case when (er->>'skipped')::int > 0 then ', ' || (er->>'skipped') || ' left out as not believable' else '' end) end,
          case when eos_share > 0 then format('end-of-service (%s%% a month, %s rule: %s)', round(eos_share * 100, 2), v_country, eos_rule) end),
        planning.sim_fmt(pay_extra_total, cur)) end);

  -- 2. VAT: registration limit and extra VAT to pay over
  rate := coalesce((select max((r->>'rate')::numeric) from jsonb_array_elements(coalesce(v_vat->'rates', '[]'::jsonb)) r where r->>'category' = 'standard'), 0);
  thr := planning.sim_threshold(v_vat->'registration_threshold');
  registered := exists (select 1 from accounting.settings s where s.tenant_id = p_tenant and nullif(btrim(s.tax_number), '') is not null)
             or exists (select 1 from einvoice.uae_profiles u where u.tenant_id = p_tenant and (u.vat_registered or nullif(btrim(u.trn), '') is not null));
  rev_base_year := (b->>'revenue')::numeric * 12;
  select sum((e->>'revenue')::numeric) * 12 / count(*) into rev_end_year
    from (select e from jsonb_array_elements(v_exp) with ordinality x(e, i) order by i desc limit 3) t;
  select (e->>'month')::date into cross_month from jsonb_array_elements(v_exp) e
   where thr is not null and (e->>'revenue')::numeric * 12 >= thr order by (e->>'m')::int limit 1;
  select sum((e->>'revenue')::numeric - (n->>'revenue')::numeric), sum((e->>'cost_of_sales')::numeric - (n->>'cost_of_sales')::numeric)
    into d_rev, d_cos
    from jsonb_array_elements(v_exp) with ordinality e1(e, i) join jsonb_array_elements(v_none) with ordinality n1(n, i) using (i);
  vat_extra := round((d_rev - d_cos) * rate / 100, 2);
  vat := jsonb_build_object(
    'applies', v_vat is not null, 'country', v_country, 'tax_name', coalesce(v_vat->>'name', 'VAT'), 'rate', rate,
    'threshold', thr, 'registered', registered, 'sales_year_now', round(rev_base_year, 2), 'sales_year_end', round(rev_end_year, 2),
    'cross_month', case when not registered and rev_base_year < coalesce(thr, 0) then cross_month end,
    'extra_vat', vat_extra,
    'say', case when v_vat is null then format('No VAT or GST is set up in the %s country pack.', coalesce(v_country, 'company'))
      else concat_ws(' ',
        case when d_rev = 0 and d_cos = 0 then 'Sales do not change, so the ' || coalesce(v_vat->>'name', 'VAT') || ' you pay over stays the same.'
             else format('If you charge %s, you would pay over about %s %s at %s%% over the period (on the change in sales less cost of sales).',
               coalesce(v_vat->>'name', 'VAT'), planning.sim_fmt(abs(vat_extra), cur), case when vat_extra >= 0 then 'more' else 'less' end, rate) end,
        case when registered or thr is null then null
             when rev_base_year < thr and cross_month is not null then
               format('Your yearly sales would pass the registration limit of %s around %s, so you would need to register.', planning.sim_fmt(thr, cur), to_char(cross_month, 'Mon YYYY'))
             when rev_base_year >= thr then
               format('Your sales (%s a year) are above the registration limit of %s, but no tax number is saved in Accounting settings.', planning.sim_fmt(rev_base_year, cur), planning.sim_fmt(thr, cur))
             else format('You stay below the registration limit of %s.', planning.sim_fmt(thr, cur)) end) end);

  -- 3. Stock: cash tied up moves with how much you sell
  stock_now := core.kpi_stock_value(p_tenant);
  select count(*), count(*) filter (where i.reorder_level is not null and coalesce(i.quantity, 0) <= i.reorder_level)
    into items_n, below_now from inventory.items i where i.tenant_id = p_tenant;
  cos0 := (b->>'cost_of_sales')::numeric;
  cos_end := (v_exp->-1->>'cost_of_sales')::numeric;
  -- How much more or less you sell by the end: from cost of sales, else from sales with the price change taken out
  vol_factor := case when cos0 > 0 then cos_end / cos0
                     when (b->>'revenue')::numeric > 0 then (v_exp->-1->>'revenue')::numeric / (b->>'revenue')::numeric
                          / case when p_months >= (lv->>'price_start')::int then 1 + (lv->>'price_pct')::numeric / 100 else 1 end end;
  stock_extra := case when vol_factor is not null then round(stock_now * (vol_factor - 1), 2) else 0 end;
  stock := jsonb_build_object(
    'applies', stock_now > 0 and vol_factor is not null, 'stock_now', stock_now, 'items', items_n, 'below_reorder_now', below_now,
    'volume_factor', round(vol_factor, 3), 'extra_tied_up', stock_extra,
    'say', case
      when stock_now = 0 then 'No stock on hand, so nothing changes here.'
      when vol_factor is null then 'No sales or cost of sales in your books, so the stock effect cannot be worked out.'
      when abs(vol_factor - 1) < 0.01 then 'You sell about the same amount, so stock levels stay where they are.'
      else format('You sell %s%% %s by the end, so keeping the same weeks of stock %s about %s of cash%s. %s of %s items are at or below their reorder level today%s.',
        round(abs(vol_factor - 1) * 100), case when vol_factor > 1 then 'more' else 'less' end,
        case when stock_extra > 0 then 'ties up' else 'frees' end, planning.sim_fmt(abs(stock_extra), cur),
        case when stock_extra > 0 then ' (not in the cash line above)' else '' end,
        below_now, items_n, case when vol_factor > 1.1 then '; reorder levels set for today''s sales will be too low' else '' end) end);

  -- 4. Approvals: more sales and more people mean more requests for the same approvers
  select count(*) into req_90 from public.approval_requests r where r.tenant_id = p_tenant and r.submitted_at >= now() - interval '90 days';
  select count(*) into pending_now from public.approval_requests r where r.tenant_id = p_tenant and r.status = 'pending';
  select count(distinct coalesce(s.approved_by, s.approver_user_id)) into approvers
    from public.approval_steps s join public.approval_requests r on r.id = s.approval_request_id
   where r.tenant_id = p_tenant and r.submitted_at >= now() - interval '90 days' and coalesce(s.approved_by, s.approver_user_id) is not null;
  heads0 := greatest((b->>'heads')::numeric, 1);
  heads_end := (v_exp->-1->>'headcount')::numeric;
  load_factor := greatest(coalesce(vol_factor, 1), 0) * 0.5 + (heads_end / heads0) * 0.5;
  per_approver_now := round(req_90 / 3.0 / greatest(approvers, 1), 1);
  per_approver_end := round(req_90 / 3.0 * load_factor / greatest(approvers, 1), 1);
  approvals := jsonb_build_object(
    'applies', req_90 > 0, 'requests_90d', req_90, 'pending_now', pending_now, 'approvers', approvers,
    'load_factor', round(load_factor, 3), 'per_approver_month_now', per_approver_now, 'per_approver_month_end', per_approver_end,
    'say', case
      when req_90 = 0 then 'No approval requests in the last 90 days, so there is nothing to scale.'
      else format('About %s requests a month per approver today (%s approver(s), %s waiting now); about %s by the end%s.',
        per_approver_now, greatest(approvers, 1), pending_now, per_approver_end,
        case when load_factor > 1.25 then ' - consider adding an approver or raising auto-approve limits' else '' end) end);

  end_cash := (v_exp->-1->>'cash')::numeric;
  adj_cash := end_cash - pay_extra_total - stock_extra;

  return jsonb_build_object(
    'enough_data', true, 'currency', cur, 'country', v_country, 'months', p_months,
    'payroll', payroll, 'vat', vat, 'stock', stock, 'approvals', approvals,
    'end_cash', end_cash, 'end_cash_after_ripple', round(adj_cash, 2),
    'assumptions', jsonb_build_array(
      'Employer contributions use the middle share of gross pay in your approved and paid pay runs from the last 6 months, leaving out runs above 60%; with none, 0% is used.',
      'End-of-service uses the first day count in the country pack rule on full monthly pay, so it is on the high side where the rule uses basic pay only.',
      'VAT assumes prices exclude VAT and all sales and cost of sales are standard-rated. Registration uses the last 3 months of the scenario times 12.',
      'Stock is assumed to move in step with cost of sales (same weeks of stock on hand).',
      'Approval load moves half with sales volume and half with headcount, from requests in the last 90 days.'),
    'note', 'This is an estimate worked out from the assumptions listed, not a forecast or a guarantee.');
end;
$$;

revoke all on function planning.sim_eos_share(text) from public, anon, authenticated;
revoke all on function planning.sim_threshold(jsonb) from public, anon, authenticated;
revoke all on function planning.sim_employer_share(uuid) from public, anon, authenticated;
revoke all on function planning.sim_ripple(uuid, jsonb, integer, integer) from public, anon;
grant execute on function planning.sim_ripple(uuid, jsonb, integer, integer) to authenticated;

notify pgrst, 'reload schema';
