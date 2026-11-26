-- 941: The explanation engine (fixed rules, no AI)
--
-- core.explain_module(p_tenant, p_module)  -> jsonb for one module screen (signed-in members)
-- core.explain_measure(p_tenant, p_measure) -> jsonb for one number
-- explain.build(tenant, module)             -> same as explain_module, without the access check (internal)
-- explain.snapshot(tenant)                  -> stores today's value of every measure (cron explain-daily-snapshot)
--
-- Three layers, applied in order:
--   1 Module: the module's measured KPIs, judged against target/warning lines, with what changed and what to do
--   2 Industry: the company's pack (95) and trade (1,319+ in core.industry_taxonomy) pick the KPIs that matter,
--     the sector's own target lines, and the pack's words (customer -> patient, item -> place)
--   3 Country: the company's country pack (214) adds VAT, e-invoicing, corporate tax, payroll, withholding,
--     invoice rules and bank holidays where they touch this module

-- Number formatting (own formatter; does not depend on intelligence.fmt)
create or replace function explain.fmt(v numeric, unit text default 'number', cur text default null)
returns text language sql immutable set search_path = '' as $$
  select case
    when v is null then 'not recorded'
    when unit = 'percent' then trim(to_char(round(v, 1), 'FM999G999G990D0')) || '%'
    when unit = 'money' then coalesce(cur || ' ', '') || case when abs(v) >= 1000000 then trim(to_char(round(v / 1000000, 2), 'FM999G990D00')) || 'm'
                                                         else trim(to_char(round(v), 'FM999G999G999G990')) end
    when unit = 'days' then trim(to_char(round(v, 1), 'FM999G990D0')) || ' day' || case when round(v, 1) = 1 then '' else 's' end
    when unit = 'hours' then trim(to_char(round(v, 1), 'FM999G990D0')) || ' hour' || case when round(v, 1) = 1 then '' else 's' end
    when unit = 'minutes' then trim(to_char(round(v), 'FM999G990')) || ' min'
    when unit = 'count' then trim(to_char(round(v), 'FM999G999G990'))
    else trim(to_char(round(v, 2), 'FM999G999G990D99'))
  end
$$;
-- to_char leaves a trailing decimal point on whole numbers with FM ... D99; tidy it
create or replace function explain.num(v numeric, unit text default 'number', cur text default null)
returns text language sql immutable set search_path = '' as $$
  select regexp_replace(regexp_replace(explain.fmt(v, unit, cur), '\.0(%| |$)', '\1'), '\.(%| |$)', '\1')
$$;

-- Industry words: "customer" -> "patient" etc. from the pack's vocabulary
create or replace function explain.words(txt text, vocab jsonb)
returns text language plpgsql immutable set search_path = '' as $$
declare k text; v text; out text := txt;
begin
  if txt is null or vocab is null or jsonb_typeof(vocab) <> 'object' then return txt; end if;
  for k, v in select key, value #>> '{}' from jsonb_each(vocab) order by length(key) desc loop
    continue when v is null or v = '';
    out := regexp_replace(out, '\m' || lower(k) || '\M', lower(v), 'g');
    out := regexp_replace(out, '\m' || initcap(k) || '\M', initcap(v), 'g');
  end loop;
  return out;
end $$;

-- Who the company is: industry pack, trade, sector, words, country pack, currency
create or replace function explain.ctx(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_code text; v_tmpl text; ip_name text; ip_pack jsonb; tx_code text; tx_name text;
  cc text; cp_name text; cp_status text; cp_pack jsonb; cur text;
begin
  select code, template into v_code, v_tmpl from core.tenant_industry where tenant_id = p_tenant;
  if v_code is null then
    select code into v_code from accounting.tenant_packs where tenant_id = p_tenant and kind = 'industry' order by installed_at desc limit 1;
  end if;
  select name, pack into ip_name, ip_pack from accounting.industry_packs where code = v_code;
  if ip_name is null then v_code := null; end if;
  if v_tmpl is not null then select code, name into tx_code, tx_name from core.industry_taxonomy where code = v_tmpl; end if;
  select code into cc from accounting.tenant_packs where tenant_id = p_tenant and kind = 'country' order by installed_at desc limit 1;
  select name, status, pack into cp_name, cp_status, cp_pack from accounting.country_packs where country = cc;
  if cp_name is null then cc := null; end if;
  select base_currency into cur from accounting.settings where tenant_id = p_tenant limit 1;
  return jsonb_build_object(
    'pack', v_code, 'pack_name', ip_name, 'sector', ip_pack->>'sector',
    'trade', tx_code, 'trade_name', tx_name,
    'industry_name', coalesce(tx_name, ip_name),
    'vocab', coalesce(ip_pack->'vocabulary', '{}'::jsonb),
    'country', cc, 'country_name', cp_name, 'country_status', cp_status,
    'currency', coalesce(cur, cp_pack->'locale'->>'currency'),
    'local_currency', cp_pack->'locale'->>'currency');
end $$;

-- Today's value of every measure, kept for "what changed"
create or replace function explain.snapshot(p_tenant uuid)
returns int language plpgsql security definer set search_path = '' as $$
declare k record; v numeric; n int := 0;
begin
  for k in select key, fn from core.kpi_measures loop
    v := core.kpi_run(p_tenant, k.fn);
    if v is not null then
      insert into explain.kpi_history (tenant_id, measure, day, value) values (p_tenant, k.key, current_date, v)
      on conflict (tenant_id, measure, day) do update set value = excluded.value;
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

create or replace function explain.snapshot_all()
returns int language plpgsql security definer set search_path = '' as $$
declare t uuid; n int := 0;
begin
  for t in select distinct tenant_id from public.tenant_members loop
    begin
      n := n + explain.snapshot(t);
    exception when others then null;
    end;
  end loop;
  delete from explain.kpi_history where day < current_date - 400;
  return n;
end $$;

-- One number, explained
create or replace function explain.measure(p_tenant uuid, p_measure text, p_ctx jsonb default null, p_value numeric default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  c jsonb := coalesce(p_ctx, explain.ctx(p_tenant));
  k record; th record; v numeric; prev record; v_status text := 'info';
  why text[] := '{}'; nxt text[] := '{}'; headline text; cur text := c->>'currency';
  ind text := coalesce(c->>'industry_name', 'businesses like yours'); hib boolean; delta numeric; better boolean; a record;
begin
  select * into k from core.kpi_measures where key = p_measure;
  if k.key is null then return null; end if;
  hib := coalesce(k.higher_is_better, true);
  v := coalesce(p_value, core.kpi_run(p_tenant, k.fn));

  if v is null then
    return jsonb_build_object('measure', k.key, 'label', explain.words(k.label, c->'vocab'), 'unit', k.unit, 'period', k.period,
      'value', null, 'display', 'not recorded', 'status', 'empty',
      'headline', explain.words(k.label || ' has no records yet.', c->'vocab'),
      'why', jsonb_build_array(explain.words(coalesce(k.description, ''), c->'vocab')),
      'next', jsonb_build_array('Start recording the work behind it in this module and the number appears here the same day.'));
  end if;

  -- keep today's value
  insert into explain.kpi_history (tenant_id, measure, day, value) values (p_tenant, k.key, current_date, v)
  on conflict (tenant_id, measure, day) do update set value = excluded.value;

  headline := k.label || ' is ' || explain.num(v, k.unit, cur) || coalesce(' (' || k.period || ')', '') || '.';
  if k.description is not null then why := array_append(why, k.description); end if;

  -- Layer 2: target lines, the sector's own first
  select * into th from explain.thresholds t
   where (k.key || ' ' || lower(coalesce(k.label, ''))) ~* t.pattern
     and (t.unit is null or t.unit = k.unit)
     and (t.sector is null or t.sector = c->>'sector')
   order by t.priority desc, length(t.pattern) desc limit 1;

  if th.id is not null then
    if hib then
      v_status := case when v >= th.good then 'good' when v <= th.act then 'act' else 'watch' end;
    else
      v_status := case when v <= th.good then 'good' when v >= th.act then 'act' else 'watch' end;
    end if;
    why := array_append(why, case v_status
      when 'good' then 'That is on target for ' || ind || ': the usual line is ' || explain.num(th.good, k.unit, cur) || case when hib then ' or more' else ' or less' end || ' (' || th.basis || ').'
      when 'watch' then 'That is between the target (' || explain.num(th.good, k.unit, cur) || ') and the warning line (' || explain.num(th.act, k.unit, cur) || ') for ' || ind || ' (' || th.basis || ').'
      else 'That is past the warning line of ' || explain.num(th.act, k.unit, cur) || ' for ' || ind || '; the usual target is ' || explain.num(th.good, k.unit, cur) || ' (' || th.basis || ').' end);
  end if;

  -- What changed: the value about 30 days ago, else the oldest we have from at least 7 days ago
  select day, value into prev from explain.kpi_history
   where tenant_id = p_tenant and measure = k.key and day <= current_date - 7
   order by abs(day - (current_date - 30)) limit 1;
  if prev.day is not null and prev.value is not null then
    delta := v - prev.value;
    if delta = 0 then
      why := array_append(why, 'It is unchanged since ' || to_char(prev.day, 'DD Mon') || '.');
    else
      better := (delta > 0) = hib;
      why := array_append(why, 'It was ' || explain.num(prev.value, k.unit, cur) || ' on ' || to_char(prev.day, 'DD Mon') || ', so it has '
        || case when delta > 0 then 'risen' else 'fallen' end || ' by ' || explain.num(abs(delta), case when k.unit = 'percent' then 'number' else k.unit end, cur)
        || case when k.unit = 'percent' then ' points' else '' end
        || case when prev.value <> 0 and k.unit <> 'percent' then ' (' || explain.num(abs(delta) / abs(prev.value) * 100, 'percent') || ')' else '' end
        || case when better then ', which is better.' else ', which is worse.' end);
      -- a number with no target line still gets a v_status from its direction of travel
      if th.id is null then
        v_status := case when better then 'good' when prev.value <> 0 and abs(delta) / abs(prev.value) >= 0.2 then 'act' else 'watch' end;
      end if;
    end if;
  elsif th.id is null then
    why := array_append(why, 'There is no fixed target for this number, so it is judged on how it moves. History starts today; the change shows from next week.');
  end if;

  -- What to do: the two most specific actions for this v_status
  for a in select x.text from explain.actions x
            where x.status in (v_status, 'any') and (k.key || ' ' || lower(coalesce(k.label, ''))) ~* x.pattern
            order by (x.pattern = '.'), x.id limit 2 loop
    nxt := array_append(nxt, a.text);
  end loop;
  if v_status = 'info' then nxt := '{}'; end if;

  return jsonb_build_object('measure', k.key, 'label', explain.words(k.label, c->'vocab'), 'unit', k.unit, 'period', k.period,
    'value', v, 'display', explain.num(v, k.unit, cur), 'status', v_status,
    'target', case when th.id is not null then jsonb_build_object('good', th.good, 'act', th.act, 'basis', th.basis, 'sector', th.sector) end,
    'headline', explain.words(headline, c->'vocab'),
    'why', (select coalesce(jsonb_agg(explain.words(w, c->'vocab')), '[]') from unnest(why) w),
    'next', (select coalesce(jsonb_agg(explain.words(w, c->'vocab')), '[]') from unnest(nxt) w));
end $$;

-- Layer 3: country checks that touch a module
create or replace function explain.country(p_tenant uuid, p_module text, p_ctx jsonb default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  c jsonb := coalesce(p_ctx, explain.ctx(p_tenant));
  cp jsonb; out jsonb := '[]'; t jsonb; r jsonb; h jsonb; nm text := c->>'country_name';
  sales12 numeric; profit numeric; fy_start date; fy text; period_end date; cur text := c->>'currency';
  same_cur boolean := coalesce(c->>'currency' = c->>'local_currency', true);
  tax_mods text[] := '{accounting,tax,finance,ceo,revenue,planning,forecasting,scenarios,countries,setup}';
  sales_mods text[] := '{accounting,tax,shop,pos,ecommerce,subscriptions,revenue,crm,countries}';
  pay_mods text[] := '{hr,compensation,workforce,accounting,countries}';
  wht_mods text[] := '{spend,procurement,accounting,tax,workforce,partners,countries}';
  hol_mods text[] := '{hr,scheduler,meetings,field,projects,accounting,finance,morning,school,pos,shop,countries}';
begin
  if c->>'country' is null then
    if p_module in ('countries','setup','tax','accounting') then
      return jsonb_build_array(jsonb_build_object('topic', 'country', 'severity', 'act',
        'text', 'No country is set up for this company, so tax, payroll and holiday rules are not checked. Install your country in Countries.'));
    end if;
    return '[]';
  end if;
  select pack into cp from accounting.country_packs where country = c->>'country';

  -- sales over 12 months and profit this financial year, from the ledger
  fy := coalesce(cp->'locale'->>'fiscal_year_start', '01-01');
  begin
    fy_start := make_date(extract(year from current_date)::int, split_part(fy, '-', 1)::int, split_part(fy, '-', 2)::int);
  exception when others then fy_start := date_trunc('year', current_date)::date; end;
  if fy_start > current_date then fy_start := (fy_start - interval '1 year')::date; end if;
  select coalesce(sum(case when a.type = 'revenue' and je.entry_date > current_date - 365 then l.credit - l.debit else 0 end), 0),
         coalesce(sum(case when je.entry_date >= fy_start then case when a.type = 'revenue' then l.credit - l.debit else -(l.debit - l.credit) end else 0 end), 0)
    into sales12, profit
    from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a on a.id = l.account_id
   where l.tenant_id = p_tenant and a.type in ('revenue', 'expense') and je.entry_date > least(current_date - 365, fy_start) and je.entry_date <= current_date;

  -- Sales tax: registration threshold and the next filing date
  if p_module = any(tax_mods || sales_mods) then
    for t in select x from jsonb_array_elements(coalesce(cp->'taxes', '[]')) x where x->>'kind' in ('vat', 'gst', 'sales_tax', 'sales') loop
      if (t->>'registration_threshold') is not null and same_cur then
        r := jsonb_build_object('topic', 'sales tax', 'severity',
          case when sales12 >= (t->>'registration_threshold')::numeric then 'act' when sales12 >= 0.8 * (t->>'registration_threshold')::numeric then 'watch' else 'info' end,
          'text', 'Your sales over the last 12 months are ' || explain.num(sales12, 'money', cur) || '. In ' || nm || ' you must register for '
            || coalesce(t->>'code', 'sales tax') || ' from ' || explain.num((t->>'registration_threshold')::numeric, 'money', cur) || '. '
            || case when sales12 >= (t->>'registration_threshold')::numeric then 'You are over it: make sure you are registered and charging it.'
                    when sales12 >= 0.8 * (t->>'registration_threshold')::numeric then 'You are within 20% of it: get ready to register.'
                    else 'You are under it for now.' end);
        out := out || r;
      end if;
      if t->>'filing_frequency' is not null then
        period_end := case t->>'filing_frequency'
          when 'monthly' then (date_trunc('month', current_date) + interval '1 month - 1 day')::date
          when 'quarterly' then (date_trunc('quarter', current_date) + interval '3 months - 1 day')::date
          when 'bimonthly' then (date_trunc('month', current_date) + interval '2 months - 1 day')::date
          when 'annual' then (fy_start + interval '1 year - 1 day')::date
          when 'annually' then (fy_start + interval '1 year - 1 day')::date
          else null end;
        out := out || jsonb_build_object('topic', 'sales tax', 'severity', case when period_end is not null and period_end - current_date <= 14 then 'watch' else 'info' end,
          'text', coalesce(t->>'name', t->>'code') || ' returns in ' || nm || ' are ' || (t->>'filing_frequency') || '.'
            || case when period_end is not null then ' The current period ends on ' || to_char(period_end, 'DD Mon YYYY') || ' (calendar periods; yours may be staggered). Reconcile sales and purchases before then.' else '' end
            || coalesce(' Standard rate ' || (select (x->>'rate') || '%' from jsonb_array_elements(t->'rates') x where x->>'category' = 'standard' limit 1) || '.', ''));
      end if;
    end loop;
  end if;

  -- E-invoicing
  if p_module = any(sales_mods || tax_mods) and cp->'einvoicing' is not null and coalesce(cp->'einvoicing'->>'mandate', 'none') <> 'none' then
    out := out || jsonb_build_object('topic', 'e-invoicing',
      'severity', case when cp->'einvoicing'->>'mandate' in ('live', 'mandatory', 'active') then 'act'
                       when (cp->'einvoicing'->>'from') is not null and (cp->'einvoicing'->>'from')::date - current_date <= 180 then 'watch' else 'info' end,
      'text', case when cp->'einvoicing'->>'mandate' in ('live', 'mandatory', 'active') then 'E-invoicing is required in ' || nm
                   else 'E-invoicing is ' || (cp->'einvoicing'->>'mandate') || ' in ' || nm end
        || coalesce(' from ' || to_char((cp->'einvoicing'->>'from')::date, 'DD Mon YYYY'), '')
        || coalesce(' through ' || (cp->'einvoicing'->>'system'), '') || '. Get-ly''s E-invoicing settings under Tax handle the format.');
  end if;

  -- Invoice content rules
  if p_module in ('accounting', 'tax', 'countries') and jsonb_array_length(coalesce(cp->'invoice_requirements', '[]')) > 0 then
    out := out || jsonb_build_object('topic', 'invoices', 'severity', 'info',
      'text', 'Invoices in ' || nm || ' must show ' || jsonb_array_length(cp->'invoice_requirements') || ' things, including '
        || (select string_agg(x, ', ') from (select jsonb_array_elements_text(cp->'invoice_requirements') x limit 4) q) || '.');
  end if;

  -- Corporate tax set-aside
  if p_module = any(tax_mods) and (cp->'corporate_tax'->>'rate') is not null then
    out := out || jsonb_build_object('topic', 'corporate tax', 'severity', case when profit > 0 then 'watch' else 'info' end,
      'text', 'Corporate tax in ' || nm || ' is ' || (cp->'corporate_tax'->>'rate') || '%'
        || case when profit > 0 and same_cur then '. Profit this financial year so far is ' || explain.num(profit, 'money', cur) || ', so set aside about '
             || explain.num(profit * (cp->'corporate_tax'->>'rate')::numeric / 100, 'money', cur) || ' (main rate; small-company rates and reliefs may lower it).'
           when profit <= 0 then '. You show no profit this financial year so far, so nothing to set aside yet.' else '.' end);
  end if;

  -- Payroll costs on top of wages
  if p_module = any(pay_mods) then
    for r in select x from jsonb_array_elements(coalesce(cp->'payroll'->'social_security', '[]')) x where (x->>'employer_pct') is not null loop
      out := out || jsonb_build_object('topic', 'payroll', 'severity', 'info',
        'text', (r->>'name') || ' adds ' || (r->>'employer_pct') || '% on top of wages'
          || coalesce(' above ' || explain.num((r->>'threshold_annual')::numeric, 'money', c->>'local_currency') || ' a year', '')
          || '. Budget for it in every hire and pay rise.');
    end loop;
    if cp->'payroll'->>'end_of_service' is not null then
      out := out || jsonb_build_object('topic', 'payroll', 'severity', 'info', 'text', 'End-of-service pay applies in ' || nm || ': ' || (cp->'payroll'->>'end_of_service') || '. Accrue it monthly.');
    end if;
  end if;

  -- Withholding on payments to suppliers
  if p_module = any(wht_mods) and jsonb_array_length(coalesce(cp->'withholding', '[]')) > 0 then
    out := out || jsonb_build_object('topic', 'withholding', 'severity', 'info',
      'text', 'When you pay some suppliers in ' || nm || ' you must hold back tax: '
        || (select string_agg(replace(x->>'service', '_', ' ') || ' ' || (x->>'rate') || '%', ', ') from (select x from jsonb_array_elements(cp->'withholding') x limit 4) q) || '.');
  end if;

  -- Bank holidays in the next 21 days
  if p_module = any(hol_mods) then
    for h in select x from jsonb_array_elements(coalesce(cp->'holidays', '[]')) x
              where (x->>'date')::date between current_date and current_date + 21 order by (x->>'date')::date loop
      out := out || jsonb_build_object('topic', 'holiday', 'severity', 'watch',
        'text', (h->>'name') || ' on ' || to_char((h->>'date')::date, 'Dy DD Mon') || ': banks are closed in ' || nm
          || '. Send payments, payroll and reminders a working day earlier, and check rotas and bookings.');
    end loop;
  end if;

  if jsonb_array_length(out) > 0 and coalesce(c->>'country_status', '') <> 'verified' then
    out := out || jsonb_build_object('topic', 'country rules', 'severity', 'watch',
      'text', 'The rules for ' || nm || ' are not yet checked against official sources. Confirm them with your accountant before you rely on them.');
  end if;
  return out;
end $$;

-- Items past their date in the module's own tables
create or replace function explain.overdue_items(p_tenant uuid, p_module text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s record; n bigint; oldest date; out jsonb := '[]';
begin
  for s in select d.* from explain.due_sources d join explain.modules m on d.schema_name = any(m.schemas) where m.key = p_module loop
    begin
      execute format(
        'select count(*), min(%1$I)::date from %2$I.%3$I where tenant_id = $1 and %1$I < now() and coalesce(%4$I::text, '''') !~* %5$L',
        s.due_col, s.schema_name, s.table_name, s.status_col,
        '(done|closed|complet|paid|cancel|resolv|void|archiv|inactive|reject|won|lost|deliver|receiv|finish|approv|expired|ended|renewed|signed|posted|settled|draft)')
        into n, oldest using p_tenant;
      if n > 0 then
        out := out || jsonb_build_object('label', s.label, 'table', s.schema_name || '.' || s.table_name, 'count', n, 'oldest', oldest,
          'text', n || ' ' || lower(s.label) || ' past their ' || replace(s.due_col, '_', ' ') || ', the oldest since ' || to_char(oldest, 'DD Mon YYYY') || '.');
      end if;
    exception when others then null;
    end;
  end loop;
  return (select coalesce(jsonb_agg(x order by (x->>'count')::bigint desc), '[]') from jsonb_array_elements(out) x);
end $$;

-- A whole module screen, explained
create or replace function explain.build(p_tenant uuid, p_module text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  m record; c jsonb := explain.ctx(p_tenant); items jsonb := '[]'; e jsonb; k record;
  country jsonb; due jsonb := '[]'; extra jsonb := '[]'; n_act int; n_watch int; n_good int; summary text;
  ip jsonb; started timestamptz := clock_timestamp();
begin
  select * into m from explain.modules where key = p_module;
  if m.key is null then raise exception 'Unknown module %', p_module using errcode = 'P0001'; end if;

  -- Layer 1 + 2: the module's measures, the company's industry KPIs first. Measures with no data are left out
  -- unless they are one of the company's own industry KPIs (then we say how to start recording it).
  for k in
    select km.key, (pk.measure is not null) as in_pack, coalesce(pk.rank, 999) as rnk
      from core.kpi_measures km
      left join intelligence.pack_kpis pk on pk.measure = km.key and pk.pack = c->>'pack'
     where (m.scope = 'pack' and pk.measure is not null)
        or (m.scope = 'module' and exists (select 1 from explain.measure_modules mm where mm.measure = km.key and mm.module = m.key))
     order by (pk.measure is null), coalesce(pk.rank, 999), km.key
  loop
    exit when clock_timestamp() - started > interval '6 seconds' or jsonb_array_length(items) >= 14;
    e := explain.measure(p_tenant, k.key, c);
    continue when e is null;
    continue when e->>'status' = 'empty' and not k.in_pack;
    continue when not k.in_pack and (e->>'value')::numeric = 0;
    items := items || (e || jsonb_build_object('industry_kpi', k.in_pack));
  end loop;

  country := explain.country(p_tenant, p_module, c);
  due := explain.overdue_items(p_tenant, p_module);

  -- Industries and Setup: how well the company's pack is set up
  if m.scope in ('industry', 'setup') then
    if c->>'pack' is null then
      extra := extra || jsonb_build_object('severity', 'act', 'text', 'No industry is chosen yet, so screens, KPIs and target lines are generic. Pick your trade in Industries.');
    else
      extra := extra || jsonb_build_object('severity', 'info', 'text', 'You run as ' || coalesce(c->>'trade_name', c->>'pack_name') || ' (' || coalesce(c->>'sector', 'no sector') || '). '
        || (select count(*) from intelligence.pack_kpis where pack = c->>'pack') || ' industry KPIs are tracked for you, judged against '
        || coalesce(c->>'sector', 'general') || ' target lines.');
    end if;
  end if;

  select count(*) filter (where x->>'status' = 'act'), count(*) filter (where x->>'status' = 'watch'), count(*) filter (where x->>'status' = 'good')
    into n_act, n_watch, n_good from jsonb_array_elements(items) x;
  n_act := n_act + (select count(*) from jsonb_array_elements(country) y where y->>'severity' = 'act') + jsonb_array_length(due);
  n_watch := n_watch + (select count(*) from jsonb_array_elements(country) y where y->>'severity' = 'watch');

  summary := case
    when jsonb_array_length(items) = 0 and jsonb_array_length(country) = 0 and jsonb_array_length(due) = 0 and jsonb_array_length(extra) = 0
      then 'Nothing here needs explaining yet: this module has no measured numbers and no items past their date.'
    else concat_ws(', ',
      case when n_act > 0 then n_act || ' to act on' end,
      case when n_watch > 0 then n_watch || ' to watch' end,
      case when n_good > 0 then n_good || ' on target' end) end;
  if summary = '' then summary := 'Nothing needs action.';
  elsif summary not like 'Nothing%' then summary := upper(left(summary, 1)) || substr(summary, 2) || '.'; end if;

  return jsonb_build_object('module', m.key, 'name', m.name,
    'context', jsonb_build_object('industry', c->>'industry_name', 'pack', c->>'pack', 'sector', c->>'sector', 'trade', c->>'trade',
                                  'country', c->>'country', 'country_name', c->>'country_name', 'country_status', c->>'country_status', 'currency', c->>'currency'),
    'summary', summary,
    'items', (select coalesce(jsonb_agg(x order by case x->>'status' when 'act' then 0 when 'watch' then 1 when 'good' then 2 when 'info' then 3 else 4 end), '[]') from jsonb_array_elements(items) x),
    'country_checks', country, 'overdue', due, 'notes', extra,
    'rules', 'Worked out by fixed rules from your records, your industry and your country. No AI.');
end $$;

-- Signed-in API (core is exposed through the REST API; explain is not)
create or replace function core.explain_module(p_tenant uuid, p_module text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null then raise exception 'You are not a member of this company' using errcode = '42501'; end if;
  if p_module in ('accounting', 'finance', 'tax', 'ceo', 'revenue', 'planning', 'forecasting', 'scenarios', 'spend', 'compensation')
     and access.gate(p_tenant, 'accounting.view') = 'deny' then
    raise exception 'Your access does not include accounting.view' using errcode = '42501';
  end if;
  return explain.build(p_tenant, p_module);
end $$;

create or replace function core.explain_measure(p_tenant uuid, p_measure text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null then raise exception 'You are not a member of this company' using errcode = '42501'; end if;
  return explain.measure(p_tenant, p_measure);
end $$;

-- Coverage, for the platform team: what the rules reach
create or replace function explain.coverage()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'modules', (select count(*) from explain.modules),
    'modules_with_measures', (select count(distinct module) from explain.measure_modules),
    'modules_pack_scope', (select count(*) from explain.modules where scope <> 'module'),
    'measures', (select count(*) from core.kpi_measures),
    'measures_with_target_lines', (select count(*) from core.kpi_measures k where exists (select 1 from explain.thresholds t where (k.key || ' ' || lower(coalesce(k.label, ''))) ~* t.pattern and (t.unit is null or t.unit = k.unit))),
    'industry_packs', (select count(*) from accounting.industry_packs),
    'industry_packs_with_kpis', (select count(distinct pack) from intelligence.pack_kpis),
    'trades', (select count(*) from core.industry_taxonomy where pack is not null),
    'trades_mapped_to_pack', (select count(*) from core.industry_taxonomy t where exists (select 1 from accounting.industry_packs p where p.code = t.pack)),
    'sectors_with_own_lines', (select count(distinct sector) from explain.thresholds where sector is not null),
    'countries', (select count(*) from accounting.country_packs),
    'countries_verified', (select count(*) from accounting.country_packs where status = 'verified'),
    'countries_with_tax_rules', (select count(*) from accounting.country_packs where jsonb_array_length(coalesce(pack->'taxes', '[]')) > 0),
    'countries_with_holidays', (select count(*) from accounting.country_packs where jsonb_array_length(coalesce(pack->'holidays', '[]')) > 0),
    'due_sources', (select count(*) from explain.due_sources))
$$;

revoke all on all functions in schema explain from public, anon, authenticated;
revoke all on function core.explain_module(uuid, text) from public, anon;
revoke all on function core.explain_measure(uuid, text) from public, anon;
grant execute on function core.explain_module(uuid, text) to authenticated;
grant execute on function core.explain_measure(uuid, text) to authenticated;

-- Daily values for "what changed"
select cron.unschedule('explain-daily-snapshot') where exists (select 1 from cron.job where jobname = 'explain-daily-snapshot');
select cron.schedule('explain-daily-snapshot', '40 2 * * *', 'select explain.snapshot_all()');
