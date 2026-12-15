-- 6450 VAT registration threshold watch.
--
-- For a company that is NOT registered for VAT / GST: how close are its last 12 months of sales to the country's
-- registration limit, and on what date will the limit be crossed if sales carry on at their recent pace?
--
-- Where the limit comes from (nothing is invented):
--   1. A limit the company typed in itself (analytics.vat_threshold_overrides), always in the company's base currency.
--   2. Otherwise the country pack (accounting.country_packs, taxes[kind vat/gst].registration_threshold), but only when
--      the pack is 'verified', an amount can be read from it (a number, {"amount","currency"}, or text such as
--      "NAD 1,000,000 ... (voluntary above NAD 200,000)": first amount = compulsory, the amount after "voluntary" =
--      voluntary), and its currency is the company's base currency (no exchange rate is guessed).
--   3. Otherwise the limit is "not set" and the card asks for one.
-- The law radar (5480) holds dated mandates, not registration limits, so there is nothing to reuse there; the same pack
-- field is read by setup check (1590) and the simulator ripple (5202), whose text reading is repeated here in vt_pack.
--
-- "Registered" is the same test as VAT reclaim finder (5950): an active tax rate above 0 and VAT booked to account 2100
-- on an invoice or bill in the last 12 months. Repeated here (vt_registered) so this build stands on its own.
--
-- Sales = revenue accounts in the posted ledger (closing entries left out, interest, dividends, gains and other income
-- left out), summed over the last 12 months. The projection simulates month by month: each month the oldest month drops
-- out and one month at the average of the last 3 months comes in, for up to 36 months. Rules only, no AI.
-- Owners, admins and accountants (analytics.ceo_role).

create table if not exists analytics.vat_threshold_overrides (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  mandatory numeric check (mandatory > 0),
  voluntary numeric check (voluntary > 0),
  updated_by uuid,
  updated_at timestamptz not null default now(),
  check (mandatory is not null or voluntary is not null)
);
alter table analytics.vat_threshold_overrides enable row level security;
revoke all on analytics.vat_threshold_overrides from public, anon, authenticated;

create or replace function analytics.vt_registered(p_tenant uuid, p_today date default current_date)
returns boolean language sql stable security definer set search_path to '' as $$
  select exists (select 1 from accounting.tax_rates r where r.tenant_id = p_tenant and r.is_active and r.rate > 0)
     and exists (select 1 from accounting.journal_lines jl
                   join accounting.journal_entries e on e.id = jl.entry_id
                   join accounting.accounts a on a.id = jl.account_id
                  where jl.tenant_id = p_tenant and a.tenant_id = p_tenant and a.code = '2100'
                    and e.tenant_id = p_tenant and e.source_type in ('invoice', 'bill')
                    and e.entry_date >= p_today - 365 and (jl.credit <> 0 or jl.debit <> 0))
$$;

-- What the country pack says for this company's country: usable only when verified and readable
create or replace function analytics.vt_pack(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_country text := intelligence.company_country(p_tenant);
  v_base text := accounting.base_currency(p_tenant);
  v_status text; v_pack jsonb; v_tax jsonb; v_raw jsonb; v_cur text; v_pcur text;
  v_mand numeric; v_vol numeric; v_text text; v_reason text;
begin
  select cp.status, cp.pack into v_status, v_pack from accounting.country_packs cp where cp.country = v_country;
  if v_pack is null then
    return jsonb_build_object('country', v_country, 'reason', 'no_pack');
  end if;
  v_pcur := v_pack #>> '{locale,currency}';
  -- the VAT / GST entry that carries a limit, else the first VAT / GST entry
  select t into v_tax from jsonb_array_elements(coalesce(v_pack->'taxes', '[]'::jsonb)) t
   where t->>'kind' in ('vat', 'gst') and jsonb_typeof(t->'registration_threshold') in ('number', 'object', 'string')
   limit 1;
  if v_tax is null then
    select t into v_tax from jsonb_array_elements(coalesce(v_pack->'taxes', '[]'::jsonb)) t where t->>'kind' in ('vat', 'gst') limit 1;
  end if;
  if v_tax is null then
    return jsonb_build_object('country', v_country, 'reason', 'no_vat_in_pack');
  end if;

  v_raw := v_tax->'registration_threshold';
  v_cur := v_pcur;
  if jsonb_typeof(v_raw) = 'number' then
    v_mand := (v_raw #>> '{}')::numeric;
  elsif jsonb_typeof(v_raw) = 'object' and jsonb_typeof(v_raw->'amount') = 'number' then
    v_mand := (v_raw->>'amount')::numeric;
    v_cur := coalesce(nullif(v_raw->>'currency', ''), v_pcur);
  elsif jsonb_typeof(v_raw) = 'string' then
    v_text := v_raw #>> '{}';
    if v_text ~ '^\s*[A-Z]{3}\s+[0-9]' then
      v_cur := substring(v_text from '^\s*([A-Z]{3})\s');
      v_mand := nullif(replace(substring(v_text from '^\s*[A-Z]{3}\s+([0-9][0-9,]*(?:\.[0-9]+)?)'), ',', ''), '')::numeric;
      v_vol := nullif(replace(coalesce(substring(v_text from '(?i)voluntary[^0-9]*([0-9][0-9,]*(?:\.[0-9]+)?)'), ''), ',', ''), '')::numeric;
    end if;
  end if;
  v_text := coalesce(v_text, case when v_raw is not null and jsonb_typeof(v_raw) <> 'null' then v_raw::text end);

  v_reason := case
    when v_mand is null or v_mand <= 0 then 'no_threshold'
    when v_status <> 'verified' then 'pack_not_verified'
    when v_cur is null or v_base is null or upper(v_cur) <> upper(v_base) then 'currency_differs'
  end;
  return jsonb_build_object('country', v_country, 'tax_name', coalesce(v_tax->>'name', 'VAT'), 'pack_status', v_status,
    'pack_currency', v_cur, 'rule_text', v_text,
    'mandatory', case when v_reason is null then v_mand end,
    'voluntary', case when v_reason is null and v_vol > 0 and v_vol < v_mand then v_vol end,
    'reason', v_reason);
end $$;

-- Sales in 12 consecutive months ending today, oldest first. Month i covers (today - i months, today - (i-1) months].
create or replace function analytics.vt_months(p_tenant uuid, p_today date default current_date)
returns table (idx int, month_end date, sales numeric)
language sql stable security definer set search_path to '' as $$
  with d as (
    select e.entry_date dt, sum(jl.credit - jl.debit) amt
      from accounting.journal_lines jl
      join accounting.journal_entries e on e.id = jl.entry_id
      join accounting.accounts a on a.id = jl.account_id
     where jl.tenant_id = p_tenant and e.tenant_id = p_tenant and a.tenant_id = p_tenant and a.type = 'revenue'
       and e.source_type <> 'closing'
       and a.name !~* '(\minterest\M|\mdividend|\mgain\M|other income|exchange)'
       and e.entry_date > (p_today - interval '12 months')::date and e.entry_date <= p_today
     group by e.entry_date)
  select 13 - g.i, (p_today - ((g.i - 1) || ' months')::interval)::date,
         coalesce(sum(d.amt) filter (where d.dt > (p_today - (g.i || ' months')::interval)::date
                                       and d.dt <= (p_today - ((g.i - 1) || ' months')::interval)::date), 0)
    from generate_series(1, 12) g(i) left join d on true
   group by g.i order by 13 - g.i
$$;

-- The date the rolling 12-month total reaches a limit, if sales carry on at the average of the last 3 months.
-- p_months = the 12 monthly totals, oldest first. null when the limit is not reached within 36 months.
create or replace function analytics.vt_cross(p_months numeric[], p_limit numeric, p_today date default current_date)
returns jsonb language plpgsql immutable set search_path to '' as $$
declare
  v_pace numeric := greatest(0, (p_months[10] + p_months[11] + p_months[12]) / 3);
  v_seq numeric[] := p_months;
  v_prev numeric; v_tot numeric; k int; frac numeric; v_date date;
begin
  if p_limit is null or p_limit <= 0 then return null; end if;
  v_prev := (select sum(x) from unnest(p_months) x);
  if v_prev >= p_limit then return jsonb_build_object('already', true); end if;
  for k in 1..36 loop
    v_seq := v_seq || v_pace;
    v_tot := v_prev - v_seq[k] + v_pace;
    if v_tot >= p_limit then
      frac := (p_limit - v_prev) / nullif(v_tot - v_prev, 0);
      v_date := ((p_today + ((k - 1) || ' months')::interval)::date) + round(coalesce(frac, 1) * 30)::int;
      return jsonb_build_object('on', v_date, 'months_away', round((v_date - p_today) / 30.4, 1));
    end if;
    v_prev := v_tot;
  end loop;
  return null;
end $$;

-- The whole answer for one company. No role check: callers are vat_threshold (checks) and the weekly job.
create or replace function analytics.vt_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_pack jsonb; v_ov record; v_mand numeric; v_vol numeric; v_source text := 'none'; v_reason text;
  v_m numeric[]; v_sales numeric; v_pace numeric; v_prior numeric; v_trend numeric; v_with int;
  v_cm jsonb; v_cv jsonb; v_status text; v_pct numeric; v_pctv numeric; v_tax text; v_sentence text; v_months jsonb;
  v_money text;
begin
  if analytics.vt_registered(p_tenant, p_today) then
    return jsonb_build_object('registered', true, 'currency', v_cur);
  end if;

  v_pack := analytics.vt_pack(p_tenant);
  v_tax := coalesce(v_pack->>'tax_name', 'VAT');
  select * into v_ov from analytics.vat_threshold_overrides o where o.tenant_id = p_tenant;
  if v_ov.mandatory is not null or v_ov.voluntary is not null then
    v_mand := v_ov.mandatory; v_vol := v_ov.voluntary; v_source := 'override';
  elsif (v_pack->>'mandatory') is not null then
    v_mand := (v_pack->>'mandatory')::numeric; v_vol := (v_pack->>'voluntary')::numeric; v_source := 'pack';
  else
    v_reason := v_pack->>'reason';
  end if;

  select array_agg(round(sales, 2) order by idx), jsonb_agg(jsonb_build_object('month_end', month_end, 'sales', round(sales, 2)) order by idx),
         count(*) filter (where sales > 0)
    into v_m, v_months, v_with from analytics.vt_months(p_tenant, p_today);
  v_sales := (select sum(x) from unnest(v_m) x);
  v_pace := greatest(0, (v_m[10] + v_m[11] + v_m[12]) / 3);
  v_prior := (v_m[7] + v_m[8] + v_m[9]) / 3;
  v_trend := case when v_prior > 0 then round(100 * ((v_m[10] + v_m[11] + v_m[12]) / 3 - v_prior) / v_prior, 1) end;

  v_cm := case when v_mand is not null then analytics.vt_cross(v_m, v_mand, p_today) end;
  v_cv := case when v_vol is not null then analytics.vt_cross(v_m, v_vol, p_today) end;
  v_pct := case when v_mand > 0 then round(100 * v_sales / v_mand, 1) end;
  v_pctv := case when v_vol > 0 then round(100 * v_sales / v_vol, 1) end;
  v_money := '';

  v_status := case
    when v_reason = 'no_vat_in_pack' then 'no_vat'
    when v_mand is null and v_vol is null then 'not_set'
    when v_mand is not null and v_sales >= v_mand then 'over'
    when v_mand is null then 'watch'
    when v_sales <= 0 then 'no_sales'
    when v_pct >= 85 or coalesce((v_cm->>'months_away')::numeric, 99) <= 6 then 'close'
    when v_cm is not null then 'watch'
    else 'clear' end;

  v_sentence := case v_status
    when 'no_vat' then 'The country pack has no VAT or GST for this country, so there is no registration limit to watch.'
    when 'not_set' then case coalesce(v_reason, '')
      when 'pack_not_verified' then 'The country pack has a limit but it has not been verified yet, so it is not used. Enter the limit from your tax office to start the watch.'
      when 'currency_differs' then format('The country pack gives its limit in %s but your books are in %s. No exchange rate is guessed: enter the limit in %s to start the watch.', v_pack->>'pack_currency', v_cur, v_cur)
      else 'The country pack holds no registration limit for this country. Enter the limit from your tax office to start the watch.' end
    when 'over' then format('Your last 12 months of sales are over the %s registration limit (%s%% of it). Registration is usually required soon after the limit is passed: check the rule for your country now.', v_tax, round(v_pct))
    when 'no_sales' then 'No sales are booked in the last 12 months, so there is nothing to measure against the limit.'
    when 'close' then format('Sales of the last 12 months are %s%% of the %s registration limit%s.', round(v_pct), v_tax,
        case when v_cm ? 'on' then ' and at the recent pace the limit is passed around ' || to_char((v_cm->>'on')::date, 'FMDD Mon YYYY') else '' end)
    when 'watch' then case when v_mand is null then 'No compulsory limit is set; only the voluntary limit is being watched.'
        else format('Sales of the last 12 months are %s%% of the %s registration limit. At the recent pace the limit is passed around %s.', round(v_pct), v_tax, to_char((v_cm->>'on')::date, 'FMDD Mon YYYY')) end
    else format('Sales of the last 12 months are %s%% of the %s registration limit, and at the recent pace they stay under it for the next 3 years.', round(v_pct), v_tax) end
    || case when v_status in ('watch', 'close', 'clear') and v_mand is not null and v_with < 3 then ' Fewer than 3 months have sales, so the projection is a rough guide.' else '' end
    || case
        when v_vol is not null and v_sales >= v_vol and v_status <> 'over' then format(' You are already above the voluntary limit (%s%% of it), so you may register before you have to.', round(v_pctv))
        when v_vol is not null and v_status <> 'over' and v_cv ? 'on' then format(' You may register voluntarily from %s of sales; at the recent pace that is reached around %s.', to_char(v_vol, 'FM999,999,999,990'), to_char((v_cv->>'on')::date, 'FMDD Mon YYYY'))
        else '' end;

  return jsonb_build_object(
    'registered', false, 'currency', v_cur, 'today', p_today, 'country', v_pack->>'country', 'tax_name', v_tax,
    'status', v_status, 'sentence', v_sentence,
    'threshold_source', v_source, 'threshold_reason', v_reason, 'pack_status', v_pack->>'pack_status', 'rule_text', v_pack->>'rule_text',
    'mandatory', v_mand, 'voluntary', v_vol,
    'sales_12m', round(v_sales, 2), 'pct_mandatory', v_pct, 'pct_voluntary', v_pctv,
    'headroom', case when v_mand is not null then round(v_mand - v_sales, 2) end,
    'monthly_pace', round(v_pace, 2), 'trend_pct', v_trend, 'months_with_sales', v_with,
    'cross_mandatory', v_cm, 'cross_voluntary', v_cv,
    'over_voluntary', v_vol is not null and v_sales >= v_vol,
    'months', v_months);
end $$;

-- What the card calls
create or replace function analytics.vat_threshold(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.vt_build(p_tenant, current_date);
end $$;

-- Type in the company's own limits (base currency). Both null clears them and goes back to the country pack.
create or replace function analytics.vat_threshold_set(p_tenant uuid, p_mandatory numeric, p_voluntary numeric default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if p_mandatory is null and p_voluntary is null then
    delete from analytics.vat_threshold_overrides where tenant_id = p_tenant;
  else
    if coalesce(p_mandatory, 1) <= 0 or coalesce(p_voluntary, 1) <= 0 then
      raise exception 'A limit must be more than zero' using errcode = '22023';
    end if;
    if p_mandatory is not null and p_voluntary is not null and p_voluntary >= p_mandatory then
      raise exception 'The voluntary limit must be below the compulsory limit' using errcode = '22023';
    end if;
    insert into analytics.vat_threshold_overrides (tenant_id, mandatory, voluntary, updated_by)
    values (p_tenant, p_mandatory, p_voluntary, (select auth.uid()))
    on conflict (tenant_id) do update set mandatory = excluded.mandatory, voluntary = excluded.voluntary,
      updated_by = excluded.updated_by, updated_at = now();
  end if;
  return analytics.vt_build(p_tenant, current_date);
end $$;

-- Weekly: tell the owners once a year when sales are over the limit, and once a year when they are close to it.
create or replace function analytics.vt_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.journal_entries e where e.tenant_id = m.tenant_id and e.entry_date >= current_date - 60)
  loop
    begin
      g := analytics.vt_build(t.tenant_id, current_date);
      if g->>'status' in ('over', 'close') then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case g->>'status' when 'over' then 'Sales are over the VAT registration limit' else 'Sales are close to the VAT registration limit' end,
               g->>'sentence', '/dashboard/accounting/taxes#vat-threshold', 'vatthr:' || (g->>'status') || ':' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.vt_registered(uuid, date), analytics.vt_pack(uuid), analytics.vt_months(uuid, date),
  analytics.vt_cross(numeric[], numeric, date), analytics.vt_build(uuid, date), analytics.vt_notify_all()
  from public, anon, authenticated;
revoke all on function analytics.vat_threshold(uuid), analytics.vat_threshold_set(uuid, numeric, numeric) from public, anon;
grant execute on function analytics.vat_threshold(uuid), analytics.vat_threshold_set(uuid, numeric, numeric) to authenticated;

select cron.schedule('vat-threshold-weekly', '40 10 * * 1', 'select analytics.vt_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'vat-threshold-weekly');
