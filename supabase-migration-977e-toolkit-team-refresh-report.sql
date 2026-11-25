-- 977e: Consulting toolkit, round 2
--  1. Refresh for every board. Items the rules added (extra.auto) that today's numbers would word or place differently
--     are "stale". Refresh updates them IN PLACE, matched by section + title with the numbers taken out, so anything a
--     person typed under them stays attached. Items people typed are never changed. Existing items that still match a
--     suggestion word for word are tagged auto once, here.
--  2. Team access. Owner, admin and accountant see all 24 frameworks with suggestions from the books. Members can open
--     and edit the people-and-process boards (catalog.team = true) without the money-based suggestions; viewers can
--     read those boards. Nobody outside the company sees anything.
--  3. Board report (analytics.toolkit_report): one document across all 24 frameworks in the shape a strategy firm hands
--     a board: governing thought, SCQA, sized recommendations ranked by value, impact/effort matrix, 90-day plan, risks,
--     KPI scorecard, one finding per framework, data confidence and every assumption written down. Fixed rules only,
--     from the books and the boards; no AI, no outside data.

-- ---------------------------------------------------------------- 2. access
alter table intelligence.framework_catalog add column if not exists team boolean not null default false;
update intelligence.framework_catalog set team = key in ('raci','sipoc','dmaic','dmadv','rca','star','decision_tree','influence_model','seven_s','pyramid','scqa','issue_tree');

-- 'full' = owner/admin/accountant (books visible), 'team' = member, 'view' = viewer; raises for anyone else
create or replace function intelligence.fw_access(p_tenant uuid)
returns text language plpgsql stable security definer set search_path = '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null then raise exception 'Not a member of this company' using errcode = '42501'; end if;
  if r in ('owner','admin','accountant') and access.gate(p_tenant, 'accounting.view') is distinct from 'deny' then return 'full'; end if;  -- 977f: null gate = allowed
  if r = 'viewer' then return 'view'; end if;
  return 'team';
end $$;

create or replace function intelligence.fw_can_open(p_tenant uuid, p_key text, p_edit boolean)
returns text language plpgsql stable security definer set search_path = '' as $$
declare a text := intelligence.fw_access(p_tenant); t boolean;
begin
  select team into t from intelligence.framework_catalog where key = p_key;
  if t is null then raise exception 'No such framework' using errcode = 'P0002'; end if;
  if a = 'full' then return a; end if;
  if not t then raise exception 'This framework uses the company''s books; ask the owner for access' using errcode = '42501'; end if;
  if p_edit and a = 'view' then raise exception 'Viewers can read these boards but not change them' using errcode = '42501'; end if;
  return a;
end $$;

-- ---------------------------------------------------------------- 1. refresh for every board
create or replace function intelligence.fw_ident(p_title text)
returns text language sql immutable set search_path = '' as $$
  select lower(btrim(regexp_replace(coalesce(p_title, ''), '[-+]?[0-9][0-9.,]*%?', '#', 'g'))) $$;

create or replace function intelligence.fw_suggestions(p_tenant uuid, p_key text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select case when p_key in ('bcg','ge_nine_box') then intelligence.framework_suggest_lines(p_tenant, p_key)
              else intelligence.framework_suggest(p_tenant, p_key) end $$;

create or replace function intelligence.fw_stale(p_tenant uuid, p_key text, p_sugg jsonb)
returns setof uuid language sql stable security definer set search_path = '' as $$
  select i.id from intelligence.framework_items i
  where i.tenant_id = p_tenant and i.framework = p_key
    and intelligence.fw_is_auto(p_key, i.note, i.extra)
    and not exists (select 1 from jsonb_array_elements(p_sugg) s
                    where s->>'section' = i.section and s->>'title' = i.title
                      and (s->>'score')::numeric is not distinct from i.score
                      and (s->>'score2')::numeric is not distinct from i.score2) $$;

create or replace function analytics.framework_refresh_auto(p_tenant uuid, p_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  sugg jsonb; s jsonb; it record; used int[] := '{}'; n_upd int := 0; n_del int := 0; n_add int := 0; idx int; pid uuid;
begin
  perform intelligence.fw_can_open(p_tenant, p_key, true);
  if intelligence.fw_access(p_tenant) <> 'full' then raise exception 'Only the owner, admins and accountants can refresh from the books' using errcode = '42501'; end if;
  sugg := intelligence.fw_suggestions(p_tenant, p_key);
  for it in select i.* from intelligence.framework_items i where i.id in (select intelligence.fw_stale(p_tenant, p_key, sugg)) order by i.sort loop
    select e.ord::int - 1 into idx from jsonb_array_elements(sugg) with ordinality e(v, ord)
      where e.v->>'section' = it.section and intelligence.fw_ident(e.v->>'title') = intelligence.fw_ident(it.title)
        and not ((e.ord::int - 1) = any(used)) order by e.ord limit 1;
    if idx is not null then
      s := sugg->idx; used := used || idx;
      update intelligence.framework_items set title = left(s->>'title', 300), note = left(s->>'note', 2000),
        score = (s->>'score')::numeric, score2 = (s->>'score2')::numeric,
        extra = coalesce(s->'extra', '{}'::jsonb) || '{"auto":true}'::jsonb, updated_by = auth.uid(), updated_at = now()
      where id = it.id;
      n_upd := n_upd + 1;
    elsif not exists (select 1 from intelligence.framework_items c where c.parent_id = it.id and not intelligence.fw_is_auto(p_key, c.note, c.extra)) then
      delete from intelligence.framework_items where id = it.id;   -- only rule-made children can go with it
      n_del := n_del + 1;
    end if;
  end loop;
  for idx in 0 .. coalesce(jsonb_array_length(sugg), 0) - 1 loop
    s := sugg->idx;
    continue when exists (select 1 from intelligence.framework_items i where i.tenant_id = p_tenant and i.framework = p_key
                          and i.section = s->>'section' and (i.title = s->>'title' or intelligence.fw_ident(i.title) = intelligence.fw_ident(s->>'title')));
    pid := null;
    if s ? 'parent' then
      select i.id into pid from intelligence.framework_items i where i.tenant_id = p_tenant and i.framework = p_key
        and intelligence.fw_ident(i.title) = intelligence.fw_ident(s->>'parent') order by i.sort limit 1;
    end if;
    insert into intelligence.framework_items (tenant_id, framework, section, parent_id, title, note, score, score2, extra, sort, created_by, updated_by)
    values (p_tenant, p_key, s->>'section', pid, left(s->>'title', 300), left(s->>'note', 2000), (s->>'score')::numeric, (s->>'score2')::numeric,
            coalesce(s->'extra', '{}'::jsonb) || '{"auto":true}'::jsonb,
            coalesce((select max(sort) + 1 from intelligence.framework_items where tenant_id = p_tenant and framework = p_key), 0), auth.uid(), auth.uid());
    n_add := n_add + 1;
  end loop;
  return jsonb_build_object('updated', n_upd, 'removed', n_del, 'added', n_add);
end $$;

-- one-off: tag items that still match a suggestion word for word as rule-made
do $$
declare r record; sugg jsonb;
begin
  for r in select distinct tenant_id, framework from intelligence.framework_items loop
    sugg := intelligence.fw_suggestions(r.tenant_id, r.framework);
    update intelligence.framework_items i set extra = i.extra || '{"auto":true}'::jsonb
    where i.tenant_id = r.tenant_id and i.framework = r.framework and not coalesce((i.extra->>'auto')::boolean, false)
      and exists (select 1 from jsonb_array_elements(sugg) s where s->>'section' = i.section and s->>'title' = i.title
                  and coalesce(s->>'note', '') = coalesce(i.note, ''));
  end loop;
end $$;

-- ---------------------------------------------------------------- API with access levels
create or replace function analytics.frameworks(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare a text := intelligence.fw_access(p_tenant);
begin
  return jsonb_build_object('access', a, 'can_edit', a <> 'view', 'can_report', a = 'full', 'frameworks', coalesce((
    select jsonb_agg(jsonb_build_object('key', c.key, 'family', c.family, 'name', c.name, 'purpose', c.purpose, 'team', c.team,
      'items', (select count(*) from intelligence.framework_items i where i.tenant_id = p_tenant and i.framework = c.key)) order by c.sort)
    from intelligence.framework_catalog c where a = 'full' or c.team), '[]'::jsonb));
end $$;

create or replace function analytics.framework(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare a text := intelligence.fw_can_open(p_tenant, p_key, false); c intelligence.framework_catalog; sugg jsonb;
begin
  select * into c from intelligence.framework_catalog where key = p_key;
  -- members get the board, not the money-based suggestions (RACI's names-only list is safe to share)
  sugg := case when a = 'full' or p_key = 'raci' then intelligence.fw_suggestions(p_tenant, p_key) else '[]'::jsonb end;
  return jsonb_build_object('key', c.key, 'family', c.family, 'name', c.name, 'purpose', c.purpose, 'how', c.how, 'layout', c.layout,
    'sections', c.sections, 'x_label', c.x_label, 'y_label', c.y_label, 'x_mid', c.x_mid, 'y_mid', c.y_mid, 'access', a,
    'base', coalesce(accounting.base_currency(p_tenant), 'USD'), 'can_edit', a <> 'view', 'can_refresh', a = 'full',
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'section', i.section, 'parent_id', i.parent_id, 'title', i.title,
        'note', i.note, 'score', i.score, 'score2', i.score2, 'extra', i.extra, 'updated_at', i.updated_at) order by i.sort, i.created_at)
      from intelligence.framework_items i where i.tenant_id = p_tenant and i.framework = p_key), '[]'::jsonb),
    'suggestions', sugg,
    'stale', case when a = 'full' then (select count(*) from intelligence.fw_stale(p_tenant, p_key, sugg)) else 0 end);
end $$;

create or replace function analytics.framework_item_save(p_tenant uuid, p_row jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_id uuid := nullif(p_row->>'id', '')::uuid; v_parent uuid := nullif(p_row->>'parent_id', '')::uuid; v_fw text := p_row->>'framework';
begin
  perform intelligence.fw_can_open(p_tenant, v_fw, true);
  if nullif(btrim(p_row->>'title'), '') is null then raise exception 'Give it a title'; end if;
  if v_parent is not null and not exists (select 1 from intelligence.framework_items where id = v_parent and tenant_id = p_tenant and framework = v_fw) then
    raise exception 'Parent not found'; end if;
  if v_id is null then
    insert into intelligence.framework_items (tenant_id, framework, section, parent_id, title, note, score, score2, extra, sort, created_by, updated_by)
    values (p_tenant, v_fw, left(coalesce(nullif(p_row->>'section', ''), 'node'), 40), v_parent, left(btrim(p_row->>'title'), 300),
            left(nullif(btrim(p_row->>'note'), ''), 2000), nullif(p_row->>'score', '')::numeric, nullif(p_row->>'score2', '')::numeric,
            coalesce(case when jsonb_typeof(p_row->'extra') = 'object' then p_row->'extra' end, '{}'::jsonb),
            coalesce((select max(sort) + 1 from intelligence.framework_items where tenant_id = p_tenant and framework = v_fw), 0), auth.uid(), auth.uid())
    returning id into v_id;
  else
    if v_parent = v_id then raise exception 'An item cannot sit under itself'; end if;
    -- a person editing a rule-made item makes it theirs: refresh will not touch it again
    update intelligence.framework_items set section = left(coalesce(nullif(p_row->>'section', ''), section), 40), parent_id = v_parent,
      title = left(btrim(p_row->>'title'), 300), note = left(nullif(btrim(p_row->>'note'), ''), 2000),
      score = nullif(p_row->>'score', '')::numeric, score2 = nullif(p_row->>'score2', '')::numeric,
      extra = (coalesce(case when jsonb_typeof(p_row->'extra') = 'object' then p_row->'extra' end, extra) - 'auto'),
      updated_by = auth.uid(), updated_at = now()
    where id = v_id and tenant_id = p_tenant and framework = v_fw;
    if not found then raise exception 'Item not found'; end if;
  end if;
  return jsonb_build_object('id', v_id);
end $$;

create or replace function analytics.framework_item_delete(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_fw text;
begin
  select framework into v_fw from intelligence.framework_items where id = p_id and tenant_id = p_tenant;
  if v_fw is null then return jsonb_build_object('ok', false); end if;
  perform intelligence.fw_can_open(p_tenant, v_fw, true);
  delete from intelligence.framework_items where id = p_id and tenant_id = p_tenant;
  return jsonb_build_object('ok', found);
end $$;

-- ---------------------------------------------------------------- 3. board report
-- what a framework says right now: the saved board if there is one, otherwise the suggestions from the books
create or replace function intelligence.fw_board(p_tenant uuid, p_key text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select case when exists (select 1 from intelligence.framework_items i where i.tenant_id = p_tenant and i.framework = p_key)
    then (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('section', i.section, 'title', i.title, 'note', i.note, 'score', i.score,
            'score2', i.score2, 'extra', i.extra, 'src', 'board')) order by i.sort, i.created_at)
          from intelligence.framework_items i where i.tenant_id = p_tenant and i.framework = p_key)
    else (select coalesce(jsonb_agg(s || '{"src":"books"}'::jsonb), '[]'::jsonb) from jsonb_array_elements(intelligence.fw_suggestions(p_tenant, p_key)) s) end $$;

create or replace function analytics.toolkit_report(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  m jsonb; base text; a text := intelligence.fw_access(p_tenant);
  rev12 numeric; exp12 numeric; profit12 numeric; cust12 int; inv12 int; first_entry date; months_books int;
  growth numeric; margin numeric; runway numeric; dso numeric; topshare numeric; overdue_pct numeric; ar_over numeric; ar_out numeric;
  ap_over numeric; cash numeric; burn numeric; heads numeric; rpe numeric;
  lines_total int; lines_item int; oneoff numeric; lines_sum numeric;
  sup_top numeric; sup_total numeric; sup_name text; sup_n int;
  comp_n int; comp_cheaper int;
  inits jsonb := '[]'::jsonb; findings jsonb := '[]'::jsonb; risks jsonb := '[]'::jsonb; kpis jsonb := '[]'::jsonb; assume jsonb := '[]'::jsonb;
  r record; v numeric; v2 numeric; t text; b jsonb; filled int := 0; empty_fw jsonb := '[]'::jsonb; c record;
  top1 jsonb; top2 jsonb; total_profit numeric; total_cash numeric; gov text; scqa jsonb; raci jsonb;
  owner_of jsonb := '{}'::jsonb;
begin
  if a <> 'full' then raise exception 'The board report uses the company''s books; only the owner, admins and accountants can open it' using errcode = '42501'; end if;
  m := coalesce((select metrics from intelligence.company_snapshots where company_id = p_tenant order by snapshot_date desc limit 1), '{}'::jsonb);
  base := coalesce(accounting.base_currency(p_tenant), 'USD');
  growth := (m->>'revenue_growth_pct')::numeric; margin := (m->>'net_margin_pct')::numeric; runway := (m->>'cash_runway_months')::numeric;
  dso := (m->>'dso_days')::numeric; topshare := (m->>'top_customer_share_pct')::numeric; overdue_pct := (m->>'ar_overdue_pct')::numeric;
  ar_over := (m->>'ar_overdue')::numeric; ar_out := (m->>'ar_outstanding')::numeric; ap_over := (m->>'ap_overdue')::numeric;
  cash := (m->>'cash_balance')::numeric; burn := (m->>'monthly_burn')::numeric; heads := (m->>'headcount')::numeric; rpe := (m->>'revenue_per_employee_annual')::numeric;

  select coalesce(sum(l.credit - l.debit) filter (where a2.type = 'revenue'), 0), coalesce(sum(l.debit - l.credit) filter (where a2.type = 'expense'), 0)
    into rev12, exp12
  from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id join accounting.accounts a2 on a2.id = l.account_id
  where l.tenant_id = p_tenant and je.entry_date > current_date - 365;
  profit12 := rev12 - exp12;
  select min(entry_date) into first_entry from accounting.journal_entries where tenant_id = p_tenant;
  months_books := coalesce((extract(year from age(current_date, first_entry)) * 12 + extract(month from age(current_date, first_entry)))::int, 0);
  select count(*), count(distinct coalesce(customer_id::text, customer_name)) into inv12, cust12 from accounting.invoices
   where tenant_id = p_tenant and status in ('sent','partial','paid') and coalesce(invoice_date, created_at::date) > current_date - 365;
  select count(*), count(*) filter (where x->>'item_id' ~* '^[0-9a-f-]{36}$') into lines_total, lines_item
    from accounting.invoices i, jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
   where i.tenant_id = p_tenant and i.status in ('sent','partial','paid') and coalesce(i.invoice_date, i.created_at::date) > current_date - 365;
  select sum(coalesce(recent,0) + coalesce(prior,0)) filter (where line = 'One-off sales'), sum(coalesce(recent,0) + coalesce(prior,0))
    into oneoff, lines_sum from intelligence.fw_lines(p_tenant);
  select s.amt, s.total, s.n, vd.name into sup_top, sup_total, sup_n, sup_name from (
    select vendor_id, sum(coalesce(base_amount, amount)) amt, sum(sum(coalesce(base_amount, amount))) over () total, count(*) over () n
    from accounting.bills where tenant_id = p_tenant and status <> 'void' and bill_date > current_date - 365 group by vendor_id order by 2 desc limit 1) s
    left join accounting.vendors vd on vd.id = s.vendor_id;
  select count(*), count(*) filter (where their_price > 0 and our_price > their_price) into comp_n, comp_cheaper from intelligence.competitors where tenant_id = p_tenant;

  -- who owns what, from the RACI board (accountable person per task)
  for r in select i.title, i.extra->>'a' acc from intelligence.framework_items i where i.tenant_id = p_tenant and i.framework = 'raci' and nullif(i.extra->>'a', '') is not null loop
    owner_of := owner_of || jsonb_build_object(lower(r.title), r.acc);
  end loop;

  -- ------------------------------------------------ recommendations, each sized and with its working shown
  -- each: key, title, why (evidence), profit (a year), cash (one-off), effort 1-3, weeks to impact, confidence, horizon, owner, steps, kpi, target, frameworks
  if coalesce(ar_over, 0) > 0 then
    inits := inits || jsonb_build_object('key','collect','title','Collect overdue invoices',
      'why', intelligence.fmt(ar_over) || ' ' || base || ' is past due' || coalesce(' (' || overdue_pct || '% of what customers owe)', '') || '. Chasing the oldest first usually brings in most of it within 60 days.',
      'profit', 0, 'cash', round(ar_over * 0.8, 0), 'effort', 1, 'weeks', 4, 'confidence', 'high', 'horizon', 'h1',
      'owner', coalesce(owner_of->>'chase overdue invoices', 'Accountant'),
      'steps', jsonb_build_array('List every overdue invoice by age and amount', 'Call the five largest this week; agree dates in writing', 'Turn on automatic reminders at 3, 10 and 30 days late'),
      'kpi', 'Overdue receivables', 'target', 'Under 10% of receivables', 'frameworks', jsonb_build_array('DMAIC','Root cause analysis','Balanced scorecard'),
      'assumption', 'Assumes 80% of overdue invoices are collectable.');
  end if;
  if dso is not null and dso > 35 and rev12 > 0 then
    v := round((dso - 30) * rev12 / 365, 0);
    inits := inits || jsonb_build_object('key','dso','title','Get paid in 30 days, not ' || round(dso),
      'why', 'Customers take ' || round(dso) || ' days to pay. Each day shaved off frees about ' || intelligence.fmt(rev12 / 365) || ' ' || base || ' of cash.',
      'profit', 0, 'cash', v, 'effort', 2, 'weeks', 10, 'confidence', 'medium', 'horizon', 'h1', 'owner', coalesce(owner_of->>'chase overdue invoices', 'Accountant'),
      'steps', jsonb_build_array('Invoice on the day work is delivered', 'Move standard terms to 30 days for new orders', 'Offer card or bank-link payment on every invoice'),
      'kpi', 'Days to get paid', 'target', '30 days', 'frameworks', jsonb_build_array('KPI tree','Balanced scorecard','SIPOC'),
      'assumption', 'Cash freed = (current days − 30) × sales per day over the last 12 months.');
  end if;
  if rev12 > 0 and (coalesce(margin, 0) < 15 or comp_cheaper = 0 and comp_n > 0) then
    v := round(rev12 * 0.03 - rev12 * 0.015, 0);
    inits := inits || jsonb_build_object('key','price','title','Raise prices 3% on renewals and new orders',
      'why', 'Net margin is ' || coalesce(margin || '%', 'unknown') || '.' || case when comp_n > 0 and comp_cheaper = 0 then ' None of the ' || comp_n || ' competitors you track is cheaper.' else '' end
        || ' Price is the fastest profit lever: it costs nothing to deliver.',
      'profit', v, 'cash', 0, 'effort', 1, 'weeks', 6, 'confidence', 'medium', 'horizon', 'h1', 'owner', coalesce(owner_of->>'set prices', 'Owner'),
      'steps', jsonb_build_array('Start with customers who buy most and complain least', 'Give 30 days'' notice with the reason', 'Track lost orders weekly for 8 weeks'),
      'kpi', 'Net margin', 'target', '+1.5 points', 'frameworks', jsonb_build_array('Porter''s five forces','Decision tree','SWOT'),
      'assumption', 'A 3% rise with half of it lost to lower volume nets about 1.5% of sales.');
  end if;
  for r in select a2.name, sum(l.debit - l.credit) amt from accounting.journal_lines l join accounting.journal_entries je on je.id = l.entry_id
           join accounting.accounts a2 on a2.id = l.account_id
           where l.tenant_id = p_tenant and a2.type = 'expense' and je.entry_date > current_date - 365
           group by a2.name having sum(l.debit - l.credit) > 0 order by 2 desc limit 3 loop
    t := coalesce(t || ', ', '') || r.name; v2 := coalesce(v2, 0) + r.amt;
  end loop;
  if coalesce(v2, 0) > 0 then
    inits := inits || jsonb_build_object('key','cost','title','Take 10% out of the three biggest costs',
      'why', t || ' add up to ' || intelligence.fmt(v2) || ' ' || base || ', ' || round(v2 / nullif(exp12, 0) * 100) || '% of all costs. Re-quote, bundle or cut volume on each.',
      'profit', round(v2 * 0.10, 0), 'cash', 0, 'effort', 2, 'weeks', 12, 'confidence', 'medium', 'horizon', 'h1', 'owner', coalesce(owner_of->>'approve supplier bills', 'Owner'),
      'steps', jsonb_build_array('Get two new quotes for each of the three', 'Stop or shrink anything not tied to a customer', 'Lock the savings into the budget'),
      'kpi', 'Costs as % of sales', 'target', '−10% on these lines', 'frameworks', jsonb_build_array('Value chain','Issue tree','MECE breakdown'),
      'assumption', '10% is a typical first-round saving from re-quoting; cost of goods may be harder to move.');
  end if;
  if coalesce(sup_total, 0) > 0 and sup_top / sup_total >= 0.3 then
    inits := inits || jsonb_build_object('key','supplier','title','Renegotiate with ' || coalesce(sup_name, 'your biggest supplier'),
      'why', 'They are ' || round(sup_top / sup_total * 100) || '% of what you buy (' || intelligence.fmt(sup_top) || ' ' || base || '). That much volume earns better terms, and relying on one supplier is a risk.',
      'profit', round(sup_top * 0.03, 0), 'cash', 0, 'effort', 2, 'weeks', 8, 'confidence', 'medium', 'horizon', 'h1', 'owner', coalesce(owner_of->>'approve supplier bills', 'Owner'),
      'steps', jsonb_build_array('Get a quote from one alternative supplier', 'Ask for 3% off or 60-day terms for a 12-month commitment', 'Keep the second supplier warm'),
      'kpi', 'Biggest supplier share of spend', 'target', 'Under 30%', 'frameworks', jsonb_build_array('Porter''s five forces','SIPOC'),
      'assumption', 'A 3% saving on that supplier''s yearly spend.');
  end if;
  if topshare is not null and topshare >= 25 and cust12 > 0 then
    inits := inits || jsonb_build_object('key','concentration','title','Win two more customers the size of your average one',
      'why', 'One customer is ' || topshare || '% of sales. If they left, about ' || intelligence.fmt(rev12 * topshare / 100) || ' ' || base || ' a year would go with them.',
      'profit', round(2 * rev12 / cust12 * greatest(coalesce(margin, 10), 5) / 100, 0), 'cash', 0, 'effort', 3, 'weeks', 16, 'confidence', 'low', 'horizon', 'h2', 'owner', 'Owner',
      'steps', jsonb_build_array('Write down why your best customers chose you', 'List 20 look-alike businesses and reach out', 'Put the biggest customer on a 12-month agreement'),
      'kpi', 'Top customer share of sales', 'target', 'Under 25%', 'frameworks', jsonb_build_array('SWOT','Porter''s five forces','MECE breakdown','2x2 matrix'),
      'assumption', 'Profit from two average customers at your current margin (5% floor).');
  end if;
  if runway is not null and runway < 6 and coalesce(burn, 0) > 0 then
    inits := inits || jsonb_build_object('key','runway','title','Secure ' || intelligence.fmt((6 - runway) * burn) || ' ' || base || ' to reach 6 months of cash',
      'why', 'Cash covers ' || round(runway, 1) || ' months of spending. Below 6 months every other decision gets made under pressure.',
      'profit', 0, 'cash', round((6 - runway) * burn, 0), 'effort', 2, 'weeks', 8, 'confidence', 'high', 'horizon', 'h1', 'owner', 'Owner',
      'steps', jsonb_build_array('Freeze spending that does not bring in sales this quarter', 'Ask the bank for an overdraft or invoice finance line now, before it is urgent', 'Review cash weekly'),
      'kpi', 'Months of cash', 'target', '6 months', 'frameworks', jsonb_build_array('Balanced scorecard','Three horizons'),
      'assumption', 'Gap = (6 − months of cash) × monthly spending.');
  end if;
  if coalesce(lines_sum, 0) > 0 and coalesce(oneoff, 0) / lines_sum > 0.4 then
    inits := inits || jsonb_build_object('key','productise','title','Turn one-off jobs into repeatable products',
      'why', round(oneoff / lines_sum * 100) || '% of sales are one-off jobs that never repeat. Repeatable products are easier to sell, price and plan.',
      'profit', round(oneoff * 0.05, 0), 'cash', 0, 'effort', 3, 'weeks', 20, 'confidence', 'low', 'horizon', 'h2', 'owner', 'Owner',
      'steps', jsonb_build_array('Group last year''s one-off jobs by what was actually delivered', 'Package the top three as fixed-price offers', 'Add them as stock items so sales are tracked by product'),
      'kpi', 'Share of sales from repeat products', 'target', 'Over 60%', 'frameworks', jsonb_build_array('BCG growth-share matrix','GE-McKinsey nine-box','Three horizons'),
      'assumption', 'Packaging adds about 5% margin on the same work.');
  end if;
  if coalesce(ap_over, 0) > 0 then
    inits := inits || jsonb_build_object('key','payables','title','Clear overdue supplier bills',
      'why', intelligence.fmt(ap_over) || ' ' || base || ' of supplier bills are past due. Late payment costs fees, discounts and goodwill.',
      'profit', 0, 'cash', -round(ap_over, 0), 'effort', 1, 'weeks', 4, 'confidence', 'high', 'horizon', 'h1', 'owner', coalesce(owner_of->>'approve supplier bills', 'Accountant'),
      'steps', jsonb_build_array('Agree a payment date with each supplier', 'Pay the ones you depend on most first', 'Set a weekly payment run'),
      'kpi', 'Overdue supplier bills', 'target', 'Zero', 'frameworks', jsonb_build_array('Balanced scorecard','SIPOC'),
      'assumption', 'Uses cash; the gain is avoided fees and supply risk.');
  end if;

  -- rank by value: profit a year counts in full, one-off cash at a quarter
  select coalesce(jsonb_agg(x.i || jsonb_build_object('rank', x.rn, 'value', x.val, 'quick_win', (x.i->>'effort')::int = 1 and x.val > 0) order by x.rn), '[]'::jsonb) into inits
  from (select i, coalesce((i->>'profit')::numeric, 0) + greatest(coalesce((i->>'cash')::numeric, 0), 0) * 0.25 val,
               row_number() over (order by coalesce((i->>'profit')::numeric, 0) + greatest(coalesce((i->>'cash')::numeric, 0), 0) * 0.25 desc) rn
        from jsonb_array_elements(inits) i) x;
  total_profit := (select coalesce(sum((i->>'profit')::numeric), 0) from jsonb_array_elements(inits) i);
  total_cash := (select coalesce(sum(greatest((i->>'cash')::numeric, 0)), 0) from jsonb_array_elements(inits) i);
  top1 := inits->0; top2 := inits->1;

  -- ------------------------------------------------ governing thought (pyramid) and SCQA
  gov := case when top1 is null then 'The books do not yet show a clear lever; fill in the boards marked "needs your input" and record a full year of sales.'
    else 'Free ' || intelligence.fmt(total_cash) || ' ' || base || ' of cash and add about ' || intelligence.fmt(total_profit) || ' ' || base
         || ' of profit a year by acting on ' || jsonb_array_length(inits) || ' moves, starting with: ' || lower(top1->>'title')
         || coalesce(' and ' || lower(top2->>'title'), '') || '.' end;
  scqa := jsonb_build_object(
    'situation', 'Sales of ' || intelligence.fmt(rev12) || ' ' || base || ' over the last 12 months from ' || cust12 || ' customers, '
      || case when profit12 >= 0 then 'a profit of ' else 'a loss of ' end || intelligence.fmt(abs(profit12)) || ' ' || base
      || coalesce(', and cash for ' || round(runway, 1) || ' months', '') || '.',
    'complication', coalesce((select string_agg(x, '; ') from (select unnest(array[
        case when runway < 6 then 'cash covers only ' || round(runway, 1) || ' months' end,
        case when margin < 10 then 'net margin is ' || margin || '%' end,
        case when topshare >= 25 then 'one customer is ' || topshare || '% of sales' end,
        case when dso > 45 then 'customers take ' || round(dso) || ' days to pay' end,
        case when growth < 0 then 'sales fell ' || abs(growth) || '% last month' end]) x) y where x is not null), 'no single measure is past its action line') || '.',
    'question', 'What should we do in the next 90 days to make the business safer and more profitable?',
    'answer', gov);

  -- ------------------------------------------------ one finding per framework (board first, books second)
  for c in select * from intelligence.framework_catalog order by sort loop
    b := intelligence.fw_board(p_tenant, c.key);
    if jsonb_array_length(coalesce(b, '[]')) = 0 then
      empty_fw := empty_fw || to_jsonb(c.name);
      findings := findings || jsonb_build_object('key', c.key, 'family', c.family, 'name', c.name, 'headline', 'Needs your input',
        'points', '[]'::jsonb, 'source', 'none', 'items', 0);
      continue;
    end if;
    filled := filled + 1;
    t := case c.key
      when 'swot' then (select count(*) filter (where e->>'section' = 's') || ' strengths, ' || count(*) filter (where e->>'section' = 'w') || ' weaknesses, '
                        || count(*) filter (where e->>'section' = 'o') || ' opportunities, ' || count(*) filter (where e->>'section' = 't') || ' threats' from jsonb_array_elements(b) e)
      when 'porter' then (select coalesce('Strongest force: ' || (select x->>'section' from jsonb_array_elements(b) x where x->>'score' is not null order by (x->>'score')::numeric desc limit 1)
                        || ' (' || max((e->>'score')::numeric) || '/5)', 'Forces not scored yet') from jsonb_array_elements(b) e)
      when 'bcg' then (select count(*) filter (where (e->>'score')::numeric >= 0.5 and (e->>'score2')::numeric >= 10) || ' stars, '
                        || count(*) filter (where (e->>'score')::numeric >= 0.5 and (e->>'score2')::numeric < 10) || ' cash cows, '
                        || count(*) filter (where (e->>'score')::numeric < 0.5 and (e->>'score2')::numeric >= 10) || ' question marks, '
                        || count(*) filter (where (e->>'score')::numeric < 0.5 and (e->>'score2')::numeric < 10) || ' dogs'
                        || case when count(*) filter (where (e->'extra'->>'new')::boolean) > 0 then ' (' || count(*) filter (where (e->'extra'->>'new')::boolean) || ' too new to judge)' else '' end
                       from jsonb_array_elements(b) e)
      when 'ge_nine_box' then (select count(*) filter (where (e->>'score')::numeric + (e->>'score2')::numeric >= 12) || ' to invest in, '
                        || count(*) filter (where (e->>'score')::numeric + (e->>'score2')::numeric between 8 and 11.99) || ' to hold, '
                        || count(*) filter (where (e->>'score')::numeric + (e->>'score2')::numeric < 8) || ' to harvest' from jsonb_array_elements(b) e)
      when 'balanced_scorecard' then (select count(*) filter (where e->>'note' like '%(on track)%') || ' on track, ' || count(*) filter (where e->>'note' like '%(act)%') || ' need action' from jsonb_array_elements(b) e)
      when 'value_chain' then (select 'Most money goes to ' || coalesce((select e->>'section' from jsonb_array_elements(b) e group by e->>'section' order by sum(coalesce((e->>'score')::numeric, 0)) desc limit 1), 'unknown') from (select 1) z)
      when 'raci' then (select count(*) || ' tasks, ' || count(*) filter (where nullif(e->'extra'->>'a', '') is null) || ' without one accountable person' from jsonb_array_elements(b) e)
      when 'vrio' then (select count(*) filter (where (e->'extra'->>'v')::boolean and (e->'extra'->>'r')::boolean and (e->'extra'->>'i')::boolean and (e->'extra'->>'o')::boolean)
                        || ' of ' || count(*) || ' resources give a lasting edge' from jsonb_array_elements(b) e)
      else jsonb_array_length(b) || ' item' || case when jsonb_array_length(b) = 1 then '' else 's' end end;
    findings := findings || jsonb_build_object('key', c.key, 'family', c.family, 'name', c.name, 'headline', t, 'items', jsonb_array_length(b),
      'source', (select case when bool_and(e->>'src' = 'board') then 'board' when bool_and(e->>'src' = 'books') then 'books' else 'mixed' end from jsonb_array_elements(b) e),
      'points', (select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('title', e->>'title', 'note', e->>'note', 'section', e->>'section'))), '[]'::jsonb)
                 from (select e from jsonb_array_elements(b) e limit 4) z));
  end loop;

  -- ------------------------------------------------ risks (threats + measures past their line), each with a mitigation
  for r in select e->>'title' title, e->>'note' note from jsonb_array_elements(intelligence.fw_board(p_tenant, 'swot')) e where e->>'section' = 't' limit 5 loop
    risks := risks || jsonb_build_object('risk', r.title, 'detail', r.note, 'likelihood', 'medium', 'impact', 'high',
      'mitigation', case when r.title ilike '%customer%' then 'Spread sales: see "Win two more customers".' when r.title ilike '%threat%' or r.title ilike '%rival%' then 'Decide to match, explain the gap or move to customers they do not serve.' else 'Name an owner and review monthly.' end);
  end loop;
  if runway < 3 then risks := risks || jsonb_build_object('risk', 'Running out of cash', 'detail', 'Cash covers ' || round(runway, 1) || ' months.', 'likelihood', 'high', 'impact', 'high', 'mitigation', 'Open a finance line now and collect overdue invoices.'); end if;
  if coalesce(sup_total, 0) > 0 and sup_top / sup_total >= 0.5 then risks := risks || jsonb_build_object('risk', 'Depending on one supplier', 'detail', coalesce(sup_name, 'One supplier') || ' is ' || round(sup_top / sup_total * 100) || '% of purchases.', 'likelihood', 'medium', 'impact', 'high', 'mitigation', 'Qualify a second supplier this quarter.'); end if;
  if (select count(*) from public.tenant_members where tenant_id = p_tenant and role in ('owner','admin')) <= 1 then
    risks := risks || jsonb_build_object('risk', 'Key-person dependence', 'detail', 'Only one person can approve and decide in the system.', 'likelihood', 'medium', 'impact', 'medium', 'mitigation', 'Give a second person admin rights and write down the top five routines.');
  end if;

  -- ------------------------------------------------ KPI scorecard
  for r in select * from (values
    ('Financial','Net margin', margin, '%', 10::numeric, true), ('Financial','Sales growth (month)', growth, '%', 0, true), ('Financial','Months of cash', runway, 'months', 6, true),
    ('Customer','Days to get paid', dso, 'days', 45, false), ('Customer','Top customer share', topshare, '%', 25, false),
    ('Process','Overdue receivables', overdue_pct, '%', 20, false), ('Learning','Sales per employee', rpe, base, null, true)) x(view, name, val, unit, line, hib) loop
    continue when r.val is null;
    kpis := kpis || jsonb_build_object('view', r.view, 'name', r.name, 'value', round(r.val, 1), 'unit', r.unit, 'line', r.line,
      'status', case when r.line is null then 'info' when (r.hib and r.val >= r.line) or (not r.hib and r.val <= r.line) then 'good' else 'act' end);
  end loop;

  -- ------------------------------------------------ assumptions and limits, written down
  assume := jsonb_build_array(
    'Figures come from the ledger, invoices and bills of the last 12 months, in ' || base || '.',
    'Market share is not known: BCG "share" compares each line with your own biggest line.',
    'Each recommendation states its own assumption; values are estimates for ranking, not forecasts.',
    'Ranking value = profit a year + 25% of one-off cash freed.');
  if months_books < 12 then assume := assume || to_jsonb('Only ' || months_books || ' months of books: growth and seasonality cannot be judged yet.'); end if;
  if lines_total > 0 and lines_item::numeric / lines_total < 0.5 then
    assume := assume || to_jsonb('Only ' || round(lines_item::numeric / lines_total * 100) || '% of invoice lines are linked to products, so product lines are grouped by description.');
  end if;

  return jsonb_build_object(
    'company', (select name from public.tenants where id = p_tenant), 'base', base, 'as_of', current_date,
    'governing_thought', gov, 'scqa', scqa,
    'headline_numbers', jsonb_build_object('sales_12m', round(rev12, 0), 'profit_12m', round(profit12, 0), 'customers', cust12, 'margin_pct', margin,
      'cash', cash, 'runway_months', runway, 'profit_upside', total_profit, 'cash_upside', total_cash),
    'recommendations', inits, 'findings', findings, 'risks', risks, 'kpis', kpis, 'assumptions', assume,
    'confidence', jsonb_build_object('months_of_books', months_books, 'invoices_12m', inv12, 'frameworks_filled', filled, 'frameworks_total', 24,
      'needs_input', empty_fw, 'lines_linked_pct', case when lines_total > 0 then round(lines_item::numeric / lines_total * 100) end));
end $$;

do $$
declare f text;
begin
  foreach f in array array['analytics.frameworks(uuid)', 'analytics.framework(uuid,text)', 'analytics.framework_item_save(uuid,jsonb)',
                           'analytics.framework_item_delete(uuid,uuid)', 'analytics.framework_refresh_auto(uuid,text)', 'analytics.toolkit_report(uuid)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
  foreach f in array array['intelligence.fw_access(uuid)', 'intelligence.fw_can_open(uuid,text,boolean)', 'intelligence.fw_ident(text)',
                           'intelligence.fw_suggestions(uuid,text)', 'intelligence.fw_stale(uuid,text,jsonb)', 'intelligence.fw_board(uuid,text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;

-- ---------------------------------------------------------------- role tests (run by every deploy)
create or replace function sysadmin.role_tests_toolkit(t_a uuid, owner_a uuid, viewer uuid, outsider uuid, p_passed int, p_failed text)
returns table(passed int, failed text) language plpgsql security definer set search_path = '' as $$
#variable_conflict use_variable
declare ok boolean; j jsonb;
begin
  passed := p_passed; failed := p_failed;
  perform set_config('request.jwt.claims', json_build_object('sub', owner_a, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  begin
    j := analytics.frameworks(t_a);
    if jsonb_array_length(j->'frameworks') = 24 and (j->>'can_report')::boolean then passed := passed + 1; else failed := failed || E'\n- toolkit: owner does not see all 24 frameworks'; end if;
    j := analytics.toolkit_report(t_a);
    if j ? 'recommendations' then passed := passed + 1; else failed := failed || E'\n- toolkit: owner board report empty'; end if;
  exception when others then failed := failed || E'\n- toolkit: owner refused: ' || sqlerrm; end;

  perform set_config('request.jwt.claims', json_build_object('sub', viewer, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  ok := false; begin perform analytics.toolkit_report(t_a); exception when others then ok := true; end;
  if ok then passed := passed + 1; else failed := failed || E'\n- toolkit: viewer could open the board report'; end if;
  ok := false; begin perform analytics.framework(t_a, 'swot'); exception when others then ok := true; end;
  if ok then passed := passed + 1; else failed := failed || E'\n- toolkit: viewer could open a books framework'; end if;
  ok := false; begin perform analytics.framework_item_save(t_a, '{"framework":"raci","section":"task","title":"x"}'); exception when others then ok := true; end;
  if ok then passed := passed + 1; else failed := failed || E'\n- toolkit: viewer could edit a board'; end if;
  begin
    j := analytics.framework(t_a, 'raci');
    if not (j->>'can_edit')::boolean then passed := passed + 1; else failed := failed || E'\n- toolkit: viewer told they can edit'; end if;
  exception when others then failed := failed || E'\n- toolkit: viewer cannot read a team board: ' || sqlerrm; end;

  if outsider is not null then
    perform set_config('request.jwt.claims', json_build_object('sub', outsider, 'role', 'authenticated', 'aal', 'aal2')::text, true);
    ok := false; begin perform analytics.frameworks(t_a); exception when others then ok := true; end;
    if ok then passed := passed + 1; else failed := failed || E'\n- toolkit: another company''s member could list frameworks'; end if;
  end if;
  return next;
end $$;
revoke all on function sysadmin.role_tests_toolkit(uuid,uuid,uuid,uuid,int,text) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('sysadmin.role_tests_body()'::regprocedure);
begin
  if position('role_tests_toolkit' in d) = 0 then
    d := replace(d, E'  IF failed <> \'\' THEN\n    RAISE EXCEPTION \'ROLE TESTS FAILED',
      E'  SELECT x.passed, x.failed INTO passed, failed FROM sysadmin.role_tests_toolkit(t_a, owner_a, viewer,\n'
      || E'    (SELECT tm.user_id FROM public.tenant_members tm WHERE tm.tenant_id = t_b AND tm.user_id NOT IN (SELECT user_id FROM public.tenant_members WHERE tenant_id = t_a) LIMIT 1),\n'
      || E'    passed, failed) x;\n\n  IF failed <> \'\' THEN\n    RAISE EXCEPTION \'ROLE TESTS FAILED');
    if position('role_tests_toolkit' in d) = 0 then raise exception 'could not hook toolkit tests into role_tests_body'; end if;
    execute d;
  end if;
end $$;

notify pgrst, 'reload schema';
