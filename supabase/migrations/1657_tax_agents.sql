-- 1657: three Brain tax agents (rules only, no AI). Registered in planning.agent_registry, so planning.run_agent
-- calls planning.scan_<key>(p_tenant) and planning.agent_keys() lists them. Each has planning.approve_<key>(p_tenant,
-- p_proposal) that does the real work once a person approves (the decide_agent hook is added by build/agent-fixes;
-- this migration does not touch decide_agent or run_agent).
--
-- Sensitivity: all three are OWNER approval, never auto (approve_* also refuses anyone but owners and admins).
--
--   vat_return_prep    Ended return periods with no return (einvoice.tax_checks -> returns_due). Proposes a DRAFT return
--                      per period with the box figures from accounting.vat_return. Approve = einvoice.create_tax_return.
--                      Never files. Only when the home country pack is verified (accounting.country_packs.status);
--                      otherwise one item: "country pack not verified - prepare manually".
--   tax_loose_ends     For each ended, unfiled return period: unmatched bank lines, posted documents with lines that have
--                      no tax code, drafts dated in the period, customers/suppliers with no tax number on taxed documents.
--                      Approve = a to-do per item (planning.act_registry).
--   tax_calendar_sync  Compares grc.key_dates (kind 'tax') with the verified country pack filing cycle for the next 12
--                      months. Missing dates -> added (core.add_tax_dates when it would add exactly the proposed dates,
--                      else the same rows inserted directly); changed dates -> a to-do to check (never edited silently).
--
-- Money: box figures use the money keys 'amount' (net) and 'value' (tax) so planning.proposal_money_scrub (1648) hides
-- them from non-finance roles; item text carries no figures.
-- Additive only. Undo: supabase/rollback/1657_tax_agents_down.sql

---------------------------------------------------------------- shared helpers
create or replace function planning.tax_agent_country(p_tenant uuid)
returns table(country text, country_name text, verified boolean)
language sql
stable
set search_path to ''
as $function$
  select tc.country, coalesce(cp.name, tc.country),
         exists (select 1 from accounting.country_packs ap where ap.country = tc.country and ap.status = 'verified')
  from core.tenant_countries tc left join core.country_packs cp on cp.code = tc.country
  where tc.tenant_id = p_tenant
  order by tc.is_home desc, tc.added_at
  limit 1;
$function$;
revoke all on function planning.tax_agent_country(uuid) from public, anon, authenticated;

-- Loads a proposal for an approve_* function and checks the caller may act on it.
create or replace function planning.tax_agent_proposal(p_tenant uuid, p_proposal uuid, p_agent text)
returns planning.agent_proposals
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare v planning.agent_proposals;
begin
  perform accounting.require_member(p_tenant);
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()
                 and m.role in ('owner', 'admin')) then
    raise exception 'Only owners and admins can approve tax agents' using errcode = '42501';
  end if;
  select * into v from planning.agent_proposals p where p.id = p_proposal and p.tenant_id = p_tenant and p.agent = p_agent;
  if v.id is null then raise exception 'Not found'; end if;
  if v.status in ('rejected', 'expired') then raise exception 'This proposal was %', v.status; end if;
  return v;
end;
$function$;
revoke all on function planning.tax_agent_proposal(uuid, uuid, text) from public, anon, authenticated;

---------------------------------------------------------------- 1. vat_return_prep
create or replace function planning.scan_vat_return_prep(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  c record;
  chk jsonb;
  per jsonb;
  v_layout text;
  vr jsonb;
  due_box text;
begin
  select * into c from planning.tax_agent_country(p_tenant);
  if c.country is null or not c.verified then
    items := jsonb_build_array(jsonb_build_object(
      'key', 'vat_prep:not_verified:' || coalesce(c.country, 'none'), 'kind', 'not_verified', 'country', c.country,
      'title', case when c.country is null then 'No home country set - prepare returns manually'
                    else 'Country pack not verified - prepare manually' end,
      'why', case when c.country is null then 'Add your country so the return cycle and boxes are known. Until then no draft return is prepared.'
                  else 'The ' || c.country_name || ' country pack is not verified, so Get-ly does not prepare draft returns. Prepare the return manually.' end,
      'task', 'Prepare the tax return manually (' || coalesce(c.country_name, 'no country set') || ')',
      'link', '/dashboard/countries', 'due_in_days', 7));
    total := 0;
    title := 'Tax returns: prepare manually';
    summary := 'Draft returns are only prepared for companies whose home country pack is verified.';
    return next; return;
  end if;

  v_layout := case when c.country = 'SA' then 'ksa_vat' else 'generic' end;
  due_box := case v_layout when 'ksa_vat' then '16' else '9' end;
  chk := (select x from jsonb_array_elements(einvoice.tax_checks(p_tenant)->'checks') x where x->>'key' = 'returns_due');
  items := '[]'::jsonb;
  for per in select e from jsonb_array_elements(coalesce(chk->'examples', '[]'::jsonb)) e
             where e->>'draft_id' is null
               and not exists (select 1 from einvoice.tax_returns t where t.tenant_id = p_tenant and t.layout = v_layout
                                 and daterange(t.period_from, t.period_to, '[]') && daterange((e->>'from')::date, (e->>'to')::date, '[]'))
             order by (e->>'from')::date
  loop
    vr := accounting.vat_return(p_tenant, (per->>'from')::date, (per->>'to')::date, v_layout, 0, 0);
    items := items || jsonb_build_object(
      'key', 'vat_prep:' || (per->>'from') || ':' || (per->>'to'), 'kind', 'draft_return', 'layout', v_layout,
      'from', per->>'from', 'to', per->>'to', 'due', per->>'due', 'overdue', coalesce((per->>'overdue')::boolean, false),
      'currency', vr->>'currency',
      'boxes', (select coalesce(jsonb_agg(jsonb_build_object('box', b->>'box', 'label', b->>'label',
                  'amount', (b->>'amount')::numeric, 'value', (b->>'vat')::numeric)), '[]'::jsonb)
                from jsonb_array_elements(vr->'boxes') b),
      'amount', (select (b->>'vat')::numeric from jsonb_array_elements(vr->'boxes') b where b->>'box' = due_box),
      'title', 'Draft return ' || to_char((per->>'from')::date, 'FMDD Mon YYYY') || ' to ' || to_char((per->>'to')::date, 'FMDD Mon YYYY'),
      'why', 'The period has ended with no return' || case when per->>'due' is not null
               then ', due ' || to_char((per->>'due')::date, 'FMDD Mon YYYY') else '' end
               || '. Approving creates a draft return from the books. It is not filed.',
      'task', left('Review draft tax return ' || (per->>'from') || ' to ' || (per->>'to'), 200),
      'link', '/dashboard/accounting/tax-returns', 'due_in_days', 3);
  end loop;
  total := jsonb_array_length(items);
  title := case when total = 0 then 'No ended period needs a draft return'
                when total = 1 then '1 draft tax return ready to create'
                else total || ' draft tax returns ready to create' end;
  summary := 'From the ' || c.country_name || ' country pack and your past returns: periods that ended with no return. '
    || 'Each draft shows the boxes from the books. Approving creates the draft only; filing stays a separate owner step.';
  return next;
end;
$function$;
revoke all on function planning.scan_vat_return_prep(uuid) from public, anon, authenticated;

create or replace function planning.approve_vat_return_prep(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v planning.agent_proposals := planning.tax_agent_proposal(p_tenant, p_proposal, 'vat_return_prep');
  c record;
  it jsonb;
  made jsonb := '[]'::jsonb;
  skipped jsonb := '[]'::jsonb;
  new_id uuid;
begin
  select * into c from planning.tax_agent_country(p_tenant);
  if c.country is null or not c.verified then
    return jsonb_build_object('created', made, 'skipped', skipped,
      'message', 'Country pack not verified - no draft return created. Prepare the return manually.');
  end if;
  for it in select x from jsonb_array_elements(v.items) x
            where x->>'kind' = 'draft_return' and not (x->>'key' = any(coalesce(v.skipped, '{}'))) loop
    begin
      new_id := einvoice.create_tax_return(p_tenant, it->>'layout', (it->>'from')::date, (it->>'to')::date);
      made := made || jsonb_build_object('id', new_id, 'from', it->>'from', 'to', it->>'to');
    exception when others then
      skipped := skipped || jsonb_build_object('from', it->>'from', 'to', it->>'to', 'reason', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('created', made, 'skipped', skipped,
    'message', jsonb_array_length(made) || ' draft return' || case when jsonb_array_length(made) = 1 then '' else 's' end
      || ' created. Nothing was filed.'
      || case when jsonb_array_length(skipped) > 0 then ' ' || jsonb_array_length(skipped) || ' skipped.' else '' end);
end;
$function$;
revoke all on function planning.approve_vat_return_prep(uuid, uuid) from public, anon;
grant execute on function planning.approve_vat_return_prep(uuid, uuid) to authenticated;

---------------------------------------------------------------- 2. tax_loose_ends
create or replace function planning.scan_tax_loose_ends(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  chk jsonb;
  per jsonb;
  f date; t date; v_due date; lbl text; due_in int;
  n int; ex jsonb;
  r record;
begin
  items := '[]'::jsonb;
  chk := (select x from jsonb_array_elements(einvoice.tax_checks(p_tenant)->'checks') x where x->>'key' = 'returns_due');
  for per in select e from jsonb_array_elements(coalesce(chk->'examples', '[]'::jsonb)) e
             order by (e->>'from')::date desc limit 4
  loop
    f := (per->>'from')::date; t := (per->>'to')::date; v_due := (per->>'due')::date;
    lbl := to_char(f, 'FMDD Mon YYYY') || ' to ' || to_char(t, 'FMDD Mon YYYY');
    due_in := greatest(least(coalesce(v_due - current_date - 3, 7), 14), 1);

    select count(*) into n from accounting.bank_lines b
      where b.tenant_id = p_tenant and b.status = 'unmatched' and b.line_date between f and t;
    if n > 0 then
      items := items || jsonb_build_object('key', 'tle:' || f || ':bank_lines', 'kind', 'bank_lines', 'from', f, 'to', t, 'due', v_due, 'count', n,
        'title', n || ' unmatched bank line' || case when n = 1 then '' else 's' end || ' (' || lbl || ')',
        'why', 'Bank lines in the return period not matched to the ledger may hide missing sales or purchases.',
        'task', left('Tax period ' || lbl || ': match ' || n || ' bank line' || case when n = 1 then '' else 's' end, 200),
        'link', '/dashboard/accounting/banking', 'due_in_days', due_in);
    end if;

    select count(*), coalesce(jsonb_agg(num order by num) filter (where true), '[]'::jsonb) into n, ex from (
      select i.invoice_number as num from accounting.invoices i
      where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
        and coalesce(i.invoice_date, i.created_at::date) between f and t and jsonb_typeof(i.line_items) = 'array'
        and exists (select 1 from jsonb_array_elements(i.line_items) l where nullif(l->>'tax_rate_id', '') is null)
      union all
      select coalesce(b.bill_number, b.vendor_ref, 'bill') from accounting.bills b
      where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date between f and t
        and jsonb_typeof(b.line_items) = 'array'
        and exists (select 1 from jsonb_array_elements(b.line_items) l where nullif(l->>'tax_rate_id', '') is null)) q;
    if n > 0 then
      items := items || jsonb_build_object('key', 'tle:' || f || ':no_tax_code', 'kind', 'no_tax_code', 'from', f, 'to', t, 'due', v_due, 'count', n,
        'documents', (select jsonb_agg(e) from (select e from jsonb_array_elements(ex) e limit 10) z),
        'title', n || ' document' || case when n = 1 then '' else 's' end || ' with lines that have no tax code (' || lbl || ')',
        'why', 'Lines with no tax code land outside the return boxes. Set a tax code on each line.',
        'task', left('Tax period ' || lbl || ': set tax codes on ' || n || ' document' || case when n = 1 then '' else 's' end, 200),
        'link', '/dashboard/accounting', 'due_in_days', due_in);
    end if;

    select count(*) into n from (
      select 1 from accounting.invoices i where i.tenant_id = p_tenant and i.status = 'draft'
        and coalesce(i.invoice_date, i.created_at::date) between f and t
      union all
      select 1 from accounting.bills b where b.tenant_id = p_tenant and b.status = 'draft' and b.bill_date between f and t) q;
    if n > 0 then
      items := items || jsonb_build_object('key', 'tle:' || f || ':drafts', 'kind', 'drafts', 'from', f, 'to', t, 'due', v_due, 'count', n,
        'title', n || ' draft document' || case when n = 1 then '' else 's' end || ' dated in the period (' || lbl || ')',
        'why', 'Drafts are not in the ledger or the return. Post or delete them before preparing the return.',
        'task', left('Tax period ' || lbl || ': post or delete ' || n || ' draft' || case when n = 1 then '' else 's' end, 200),
        'link', '/dashboard/accounting', 'due_in_days', due_in);
    end if;

    for r in
      select 'customer' as side, c.id, coalesce(c.name, 'No name') as name, count(*) as docs
      from accounting.invoices i join accounting.customers c on c.id = i.customer_id and c.tenant_id = p_tenant
      where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid') and coalesce(i.tax_amount, 0) <> 0
        and coalesce(i.invoice_date, i.created_at::date) between f and t and nullif(btrim(coalesce(c.tax_number, '')), '') is null
      group by c.id, c.name
      union all
      select 'supplier', v.id, coalesce(v.name, 'No name'), count(*)
      from accounting.bills b join accounting.vendors v on v.id = b.vendor_id and v.tenant_id = p_tenant
      where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and coalesce(b.tax_amount, 0) <> 0
        and b.bill_date between f and t and nullif(btrim(coalesce(v.tax_number, '')), '') is null
      group by v.id, v.name
      order by 4 desc, 3 limit 10
    loop
      items := items || jsonb_build_object('key', 'tle:' || f || ':taxno:' || r.id, 'kind', r.side || '_tax_number', 'party_id', r.id,
        'party', r.name, 'from', f, 'to', t, 'due', v_due, 'count', r.docs,
        'title', initcap(r.side) || ' ' || r.name || ' has no tax number (' || lbl || ')',
        'why', 'On ' || r.docs || ' taxed document' || case when r.docs = 1 then '' else 's' end || ' in the period. '
               || case when r.side = 'customer' then 'Business customers usually need their number on a full tax invoice.'
                       else 'A reclaim is usually backed by a tax invoice showing the supplier''s number.' end,
        'task', left('Add tax number for ' || r.side || ' ' || r.name, 200),
        'link', case when r.side = 'customer' then '/dashboard/accounting/customers' else '/dashboard/accounting/vendors' end,
        'due_in_days', due_in);
    end loop;
  end loop;
  total := jsonb_array_length(items);
  title := case when total = 0 then 'No tax loose ends in open return periods'
                when total = 1 then '1 tax loose end to clear before the return'
                else total || ' tax loose ends to clear before the return' end;
  summary := 'For each return period that has ended with no filed return: unmatched bank lines, posted documents with lines '
    || 'that have no tax code, drafts dated in the period, and customers or suppliers with no tax number on taxed documents. '
    || 'Approving adds a to-do for each.';
  return next;
end;
$function$;
revoke all on function planning.scan_tax_loose_ends(uuid) from public, anon, authenticated;

create or replace function planning.approve_tax_loose_ends(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare v planning.agent_proposals := planning.tax_agent_proposal(p_tenant, p_proposal, 'tax_loose_ends');
begin
  return planning.act_registry(p_tenant, v.items, v.skipped, 'tax loose ends');
end;
$function$;
revoke all on function planning.approve_tax_loose_ends(uuid, uuid) from public, anon;
grant execute on function planning.approve_tax_loose_ends(uuid, uuid) to authenticated;

---------------------------------------------------------------- 3. tax_calendar_sync
-- Same periods and titles as core.add_tax_dates, limited to dates due in the next 12 months.
create or replace function planning.tax_calendar_expected(p_tenant uuid)
returns table(country text, country_name text, verified boolean, title text, due_on date, period_end date, note text, seq int)
language plpgsql
stable
set search_path to ''
as $function$
declare
  c record; v_months int; v_end date; v_due date; i int; guard int;
begin
  for c in select p.*, exists (select 1 from accounting.country_packs ap where ap.country = p.code and ap.status = 'verified') as ver
           from core.country_packs p join core.tenant_countries t on t.country = p.code and t.tenant_id = p_tenant
           where p.tax_return_every is not null and p.tax_return_due_days is not null
           order by t.is_home desc, t.added_at loop
    v_months := case c.tax_return_every when 'month' then 1 when 'two_months' then 2 when 'quarter' then 3 else 12 end;
    v_end := (date_trunc('year', current_date)
              + make_interval(months => ((extract(month from current_date)::int - 1) / v_months) * v_months))::date - 1;
    i := 0; guard := 0;
    while guard < 30 loop
      guard := guard + 1;
      v_due := v_end + c.tax_return_due_days;
      exit when v_due > current_date + 365;
      if v_due >= current_date then
        i := i + 1;
        country := c.code; country_name := c.name; verified := c.ver; due_on := v_due; period_end := v_end; seq := i;
        title := coalesce(c.tax_name, 'Tax') || ' return, ' || c.name || ', period to ' || to_char(v_end, 'DD Mon YYYY');
        note := 'Added from the ' || c.name || ' country pack. Usual cycle: every ' || replace(c.tax_return_every, '_', ' ') || ', due '
                || c.tax_return_due_days || ' days after the period. Check your own filing frequency.';
        return next;
      end if;
      v_end := ((v_end + 1) + make_interval(months => v_months))::date - 1;
    end loop;
  end loop;
end;
$function$;
revoke all on function planning.tax_calendar_expected(uuid) from public, anon, authenticated;

create or replace function planning.scan_tax_calendar_sync(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
begin
  if not exists (select 1 from core.tenant_countries tc where tc.tenant_id = p_tenant) then
    items := jsonb_build_array(jsonb_build_object('key', 'taxcal:no_country', 'kind', 'no_country',
      'title', 'No country set, so no tax dates can be added',
      'why', 'Add your country so its filing cycle can be put on the calendar.',
      'task', 'Add your company''s country', 'link', '/dashboard/countries', 'due_in_days', 7));
    total := 1; title := 'Tax calendar: add your country first';
    summary := 'Tax filing dates come from the verified country pack of each country your company works in.';
    return next; return;
  end if;

  select coalesce(jsonb_agg(x order by x->>'due_on', x->>'title'), '[]'::jsonb) into items from (
    -- unverified packs: say so, add nothing
    select distinct on (e.country) jsonb_build_object('key', 'taxcal:not_verified:' || e.country, 'kind', 'not_verified',
      'country', e.country, 'due_on', null,
      'title', 'Country pack not verified - add ' || e.country_name || ' tax dates manually',
      'why', 'The ' || e.country_name || ' country pack is not verified, so its filing cycle is not put on your calendar.',
      'task', 'Add ' || e.country_name || ' tax filing dates manually', 'link', '/dashboard/countries', 'due_in_days', 7) as x
    from planning.tax_calendar_expected(p_tenant) e where not e.verified
    union all
    select jsonb_build_object('key', 'taxcal:missing:' || e.country || ':' || e.period_end, 'kind', 'missing',
      'country', e.country, 'title', e.title, 'due_on', e.due_on, 'period_end', e.period_end, 'note', e.note, 'seq', e.seq,
      'why', 'Not on your key dates. Due ' || to_char(e.due_on, 'FMDD Mon YYYY') || ' from the ' || e.country_name || ' country pack.',
      'task', left('Add key date: ' || e.title, 200), 'link', '/dashboard/grc', 'due_in_days', 1)
    from planning.tax_calendar_expected(p_tenant) e
    where e.verified and not exists (select 1 from grc.key_dates k where k.tenant_id = p_tenant and k.kind = 'tax' and k.title = e.title)
    union all
    select jsonb_build_object('key', 'taxcal:changed:' || k.id, 'kind', 'changed', 'key_date_id', k.id,
      'country', e.country, 'title', e.title, 'due_on', e.due_on, 'current_due_on', k.due_on, 'period_end', e.period_end,
      'why', 'Your key date says ' || to_char(k.due_on, 'FMDD Mon YYYY') || '; the ' || e.country_name || ' country pack gives '
             || to_char(e.due_on, 'FMDD Mon YYYY') || '. Check with the tax office which is right.',
      'task', left('Check due date: ' || e.title, 200), 'link', '/dashboard/grc', 'due_in_days', 3)
    from planning.tax_calendar_expected(p_tenant) e
    join grc.key_dates k on k.tenant_id = p_tenant and k.kind = 'tax' and k.title = e.title and k.done_on is null
    where e.verified and k.due_on <> e.due_on
  ) q;
  total := jsonb_array_length(items);
  title := case when total = 0 then 'Tax calendar is up to date for the next 12 months'
                else (select count(*) from jsonb_array_elements(items) x where x->>'kind' = 'missing') || ' tax date(s) to add, '
                     || (select count(*) from jsonb_array_elements(items) x where x->>'kind' = 'changed') || ' to check' end;
  summary := 'Compared your tax key dates with the filing cycle in each verified country pack for the next 12 months. '
    || 'Approving adds the missing dates and a to-do to check any date that differs. Dates are never changed silently.';
  return next;
end;
$function$;
revoke all on function planning.scan_tax_calendar_sync(uuid) from public, anon, authenticated;

create or replace function planning.approve_tax_calendar_sync(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v planning.agent_proposals := planning.tax_agent_proposal(p_tenant, p_proposal, 'tax_calendar_sync');
  todo jsonb;
  added int := 0;
  how text;
  n_missing int; n_expected int; n_countries int; all_verified boolean;
  it jsonb;
  tasks jsonb;
begin
  create temp table if not exists tax_cal_pick (title text, due_on date, note text) on commit drop;
  truncate tax_cal_pick;
  -- only proposed missing dates that are still expected now, still missing, and not skipped
  insert into tax_cal_pick
  select e.title, e.due_on, e.note
  from jsonb_array_elements(v.items) x
  join planning.tax_calendar_expected(p_tenant) e on e.title = x->>'title' and e.verified
  where x->>'kind' = 'missing' and not (x->>'key' = any(coalesce(v.skipped, '{}')))
    and not exists (select 1 from grc.key_dates k where k.tenant_id = p_tenant and k.kind = 'tax' and k.title = e.title);
  select count(*) into n_missing from tax_cal_pick;

  select count(distinct e.country), bool_and(e.verified), count(*) filter (where e.verified
           and not exists (select 1 from grc.key_dates k where k.tenant_id = p_tenant and k.kind = 'tax' and k.title = e.title))
    into n_countries, all_verified, n_expected
  from planning.tax_calendar_expected(p_tenant) e;

  if n_missing > 0 and n_countries = 1 and all_verified and n_missing = n_expected then
    -- core.add_tax_dates adds exactly these dates (same periods, titles and notes)
    added := core.add_tax_dates(p_tenant, (select max(e.seq) from planning.tax_calendar_expected(p_tenant) e));
    how := 'core.add_tax_dates';
  elsif n_missing > 0 then
    -- several countries, an unverified one, or some skipped: add only the approved dates, same format
    insert into grc.key_dates (tenant_id, title, kind, due_on, repeats, remind_days, owner_id, note)
    select p_tenant, p.title, 'tax', p.due_on, 'none', 14, auth.uid(), p.note from tax_cal_pick p;
    get diagnostics added = row_count;
    how := 'direct';
  end if;

  select coalesce(jsonb_agg(x), '[]'::jsonb) into todo from jsonb_array_elements(v.items) x
    where x->>'kind' in ('changed', 'not_verified', 'no_country') and not (x->>'key' = any(coalesce(v.skipped, '{}')));
  tasks := planning.act_registry(p_tenant, todo, '{}', 'tax calendar');
  return jsonb_build_object('dates_added', added, 'added_via', how, 'tasks', tasks->'tasks',
    'message', added || ' tax date' || case when added = 1 then '' else 's' end || ' added to your key dates. ' || (tasks->>'message'));
end;
$function$;
revoke all on function planning.approve_tax_calendar_sync(uuid, uuid) from public, anon;
grant execute on function planning.approve_tax_calendar_sync(uuid, uuid) to authenticated;

---------------------------------------------------------------- registry
insert into planning.agent_registry (key, module, name) values
  ('vat_return_prep', 'Tax', 'VAT return preparation'),
  ('tax_loose_ends', 'Tax', 'Tax loose ends'),
  ('tax_calendar_sync', 'Tax', 'Tax calendar sync')
on conflict do nothing;

notify pgrst, 'reload schema';
