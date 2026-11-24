-- 940: Deeper root cause: two factors together, change over time, and "is it the data or the operation?"
--
-- intelligence.ops_daily: one row of operations numbers per company per day (cron 'ops-daily-snapshot', 02:35 UTC),
--   so every number gets a history: "7 now against 3 on 14 Nov".
-- intelligence.cause_extra(p_tenant, p_metric, recs, dims, names), merged into ops_causes:
--   pairs        two factors together: "All 2 where supplier is Acme share the same confirmation: Never confirmed."
--   trend        when the records behind the number began, by week, and the number a week ago from ops_daily;
--                findings "most began in the last 2 weeks: something changed" or "a long-standing backlog".
--   data_checks  signs the records are out of date rather than the work being late (tracking number on an unshipped
--                order, made in full but not closed, visit recorded but job open, supplier bill on an undelivered
--                order, no stock movement in 6 months) and whether an empty field is a habit across all records
--                (a data gap) or only on the problem ones (a real gap).

create table if not exists intelligence.ops_daily (
  company_id uuid not null,
  day date not null,
  metrics jsonb not null,
  primary key (company_id, day)
);
alter table intelligence.ops_daily enable row level security;

create or replace function intelligence.snapshot_ops()
returns int language plpgsql volatile security definer set search_path = '' as $$
declare t uuid; n int := 0;
begin
  for t in select distinct company_id from intelligence.company_snapshots loop
    insert into intelligence.ops_daily(company_id, day, metrics) values (t, current_date, intelligence.ops_metrics(t))
    on conflict (company_id, day) do update set metrics = excluded.metrics;
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function intelligence.cause_extra(p_tenant uuid, p_metric text, recs jsonb, dims text[], names text[])
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  checks text[] := array['Stock','Start','Components','Booking','Confirmation','Waiting on','Reminder','Approval','Status'];
  i int; j int; cnt int := coalesce(jsonb_array_length(recs), 0); cand jsonb := '[]'::jsonb; c record; pairs text[] := '{}'; seen text[] := '{}';
  d date[]; weeks jsonb; recent int; old int; tr text[] := '{}'; prev record; nowv numeric;
  dc text[] := '{}'; k int; tot int; r numeric; thing text;
begin
  -- Two factors together: every record with A = x also has B = y (and that is not true of all records)
  if cnt >= 3 then
    for i in 1 .. coalesce(array_length(dims, 1), 0) loop
      continue when names[i] = any(checks);
      for j in 1 .. array_length(dims, 1) loop
        continue when j = i;
        for c in
          with x as (select coalesce(nullif(e->>dims[i], ''), 'Not set') a, coalesce(nullif(e->>dims[j], ''), 'Not set') b from jsonb_array_elements(recs) e),
          na as (select a, count(*) n from x group by a), nb as (select b, count(*) n from x group by b),
          cell as (select a, b, count(*) n from x group by a, b)
          select cell.a, cell.b, cell.n from cell join na on na.a = cell.a join nb on nb.b = cell.b
           where cell.n = na.n and cell.n >= 2 and na.n < cnt and nb.n < cnt and cell.a <> 'Not set' and cell.b <> 'Not set'
        loop
          cand := cand || jsonb_build_object('n', c.n, 'key', dims[i]||'='||c.a,
            'text', 'All '||c.n||' where '||lower(names[i])||' is '||c.a||' share the same '||lower(names[j])||': '||c.b||'.');
        end loop;
      end loop;
    end loop;
    for c in select e from jsonb_array_elements(cand) e order by (e->>'n')::int desc loop
      continue when (c.e->>'key') = any(seen);
      pairs := array_append(pairs, c.e->>'text'); seen := array_append(seen, c.e->>'key');
      exit when array_length(pairs, 1) >= 3;
    end loop;
  end if;

  -- When the records behind the number began
  d := case p_metric
    when 'orders_stuck' then array(select o.paid_at::date from commerce.orders o where o.tenant_id = p_tenant and o.shipped_at is null and o.cancelled_at is null and o.paid_at is not null and o.paid_at < now() - interval '2 days')
    when 'production_late' then array(select mo.due_date from mfg.orders mo where mo.tenant_id = p_tenant and mo.due_date < current_date and mo.done_at is null and coalesce(mo.status, '') not in ('done', 'cancelled'))
    when 'jobs_overdue' then array(select j2.resolve_due::date from field.jobs j2 where j2.tenant_id = p_tenant and j2.completed_at is null and j2.cancelled_at is null and j2.resolve_due < now())
    when 'pos_overdue' then array(select coalesce(po.supplier_promised_date, po.expected_date) from accounting.purchase_orders po where po.tenant_id = p_tenant and coalesce(po.supplier_promised_date, po.expected_date) < current_date
                                    and coalesce(po.status, '') not in ('received', 'closed', 'cancelled', 'rejected', 'draft') and not exists (select 1 from procure.receipts rc where rc.po_id = po.id))
    when 'tickets_old' then array(select t.created_at::date from chat.tickets t where t.tenant_id = p_tenant and t.solved_at is null and t.closed_at is null and t.created_at < now() - interval '7 days')
    when 'noshow_pct_30d' then array(select b.starts_at::date from scheduler.bookings b where b.tenant_id = p_tenant and b.starts_at between now() - interval '30 days' and now() and b.attendance in ('no_show', 'noshow', 'absent'))
    when 'ar_overdue' then array(select iv.due_date from accounting.invoices iv where iv.tenant_id = p_tenant and iv.due_date < current_date and coalesce(iv.status, '') not in ('paid', 'void', 'draft', 'cancelled')
                                   and iv.amount - coalesce(iv.amount_paid, 0) - coalesce(iv.amount_credited, 0) > 0)
    when 'ap_overdue' then array(select bl.due_date from accounting.bills bl where bl.tenant_id = p_tenant and bl.status in ('open', 'partial') and bl.due_date < current_date and bl.amount - coalesce(bl.amount_paid, 0) > 0)
    else null end;
  if d is not null and array_length(d, 1) > 0 then
    select jsonb_agg(jsonb_build_object('week', w, 'n', (select count(*) from unnest(d) x where x >= w and x < w + 7)) order by w)
      into weeks from generate_series(date_trunc('week', current_date)::date - 49, date_trunc('week', current_date)::date, 7) w;
    weeks := jsonb_build_array(jsonb_build_object('week', null, 'n', (select count(*) from unnest(d) x where x < date_trunc('week', current_date)::date - 49))) || weeks;
    select count(*) filter (where x >= current_date - 14), count(*) filter (where x < current_date - 30) into recent, old from unnest(d) x;
    tot := array_length(d, 1);
    if tot >= 2 and recent::numeric / tot >= 0.6 then tr := array_append(tr, case when recent = tot then 'All '||tot else recent||' of '||tot end||' began in the last 2 weeks: something changed recently.');
    elsif tot >= 2 and old::numeric / tot >= 0.6 then tr := array_append(tr, case when old = tot then 'All '||tot else old||' of '||tot end||' began more than a month ago: a long-standing backlog, not a new problem.');
    elsif tot >= 2 then tr := array_append(tr, 'They began at different times: a steady leak rather than one event.'); end if;
  end if;
  -- The number a week ago (history starts the day ops_daily was first filled)
  select od.day, od.metrics into prev from intelligence.ops_daily od where od.company_id = p_tenant and od.day <= current_date - 7 order by od.day desc limit 1;
  nowv := (intelligence.ops_metrics(p_tenant)->>p_metric)::numeric;
  if prev.day is not null and (prev.metrics ? p_metric) and nowv is not null then
    tr := array_append(tr, intelligence.fmt(nowv)||' now against '||intelligence.fmt((prev.metrics->>p_metric)::numeric)||' on '||to_char(prev.day, 'DD Mon')||'.');
  end if;

  -- Is it the data or the operation?
  if p_metric = 'orders_stuck' then
    select count(*) into k from commerce.orders o where o.tenant_id = p_tenant and o.shipped_at is null and o.cancelled_at is null and o.paid_at is not null and o.paid_at < now() - interval '2 days' and nullif(trim(o.tracking), '') is not null;
    if k > 0 then dc := array_append(dc, k||' already have a tracking number: they may have shipped without being marked as shipped.'); end if;
  elsif p_metric = 'production_late' then
    select count(*) into k from mfg.orders mo where mo.tenant_id = p_tenant and mo.due_date < current_date and mo.done_at is null and coalesce(mo.status, '') not in ('done', 'cancelled') and coalesce(mo.produced, 0) >= mo.quantity and mo.quantity > 0;
    if k > 0 then dc := array_append(dc, k||' are made in full but not closed: the order may be finished on the floor.'); end if;
  elsif p_metric = 'jobs_overdue' then
    select count(*) into k from field.jobs j2 where j2.tenant_id = p_tenant and j2.completed_at is null and j2.cancelled_at is null and j2.resolve_due < now() and (j2.arrived_at is not null or nullif(trim(j2.work_summary), '') is not null);
    if k > 0 then dc := array_append(dc, k||' have a visit or work notes recorded: the work may be done but the job not closed.'); end if;
    select round(count(*) filter (where technician_id is null)::numeric / nullif(count(*), 0) * 100), count(*) into r, tot from field.jobs where tenant_id = p_tenant and created_at > now() - interval '180 days';
    thing := 'jobs'; if exists (select 1 from jsonb_array_elements(recs) e where e->>'tech' is null) then
      dc := array_append(dc, case when r >= 80 then 'Technician is empty on '||r||'% of all '||thing||', not just these: probably a field nobody fills in, so it is not the cause.'
                                  when r <= 30 then 'Only '||r||'% of all '||thing||' have no technician, so these really were left unassigned.'
                                  else 'Technician is empty on '||r||'% of all '||thing||': partly a data habit, partly unassigned work.' end); end if;
  elsif p_metric = 'pos_overdue' then
    select count(*) into k from accounting.purchase_orders po where po.tenant_id = p_tenant and coalesce(po.supplier_promised_date, po.expected_date) < current_date
       and coalesce(po.status, '') not in ('received', 'closed', 'cancelled', 'rejected', 'draft') and not exists (select 1 from procure.receipts rc where rc.po_id = po.id)
       and exists (select 1 from accounting.bills bl where bl.po_id = po.id);
    if k > 0 then dc := array_append(dc, k||' already have a supplier bill: the goods may have arrived without being booked in.'); end if;
  elsif p_metric = 'reorder_items' then
    select count(*) into k from inventory.items i where i.tenant_id = p_tenant and i.reorder_level > 0 and coalesce(i.quantity, 0) <= i.reorder_level
       and not exists (select 1 from inventory.movements mv where mv.item_id = i.id and mv.created_at > now() - interval '180 days');
    if k > 0 then dc := array_append(dc, k||' have had no stock movement in 6 months: the count may be stale rather than low. Count them before reordering.'); end if;
    select round(count(*) filter (where vendor_id is null)::numeric / nullif(count(*), 0) * 100) into r from inventory.items where tenant_id = p_tenant;
    if exists (select 1 from jsonb_array_elements(recs) e where e->>'supplier' is null) then
      dc := array_append(dc, case when r >= 80 then 'Supplier is empty on '||r||'% of all items, not just these: set suppliers across the catalogue, not only here.'
                                  when r <= 30 then 'Only '||r||'% of all items have no supplier, so these were missed.'
                                  else 'Supplier is empty on '||r||'% of all items.' end); end if;
  elsif p_metric = 'tickets_old' then
    select round(count(*) filter (where team_id is null)::numeric / nullif(count(*), 0) * 100) into r from chat.tickets where tenant_id = p_tenant and created_at > now() - interval '180 days';
    if exists (select 1 from jsonb_array_elements(recs) e where e->>'team' is null) then
      dc := array_append(dc, case when r >= 80 then 'Team is empty on '||r||'% of all tickets: teams are not in use, so it is not the cause.'
                                  when r <= 30 then 'Only '||r||'% of all tickets have no team, so these slipped past routing.'
                                  else 'Team is empty on '||r||'% of all tickets.' end); end if;
  end if;

  return jsonb_build_object('pairs', to_jsonb(pairs), 'trend', jsonb_build_object('weeks', coalesce(weeks, '[]'::jsonb), 'findings', to_jsonb(tr),
           'history_from', (select min(day) from intelligence.ops_daily where company_id = p_tenant)), 'data_checks', to_jsonb(dc));
end $$;

do $mig$
declare src text;
begin
  src := pg_get_functiondef('intelligence.ops_causes(uuid,text)'::regprocedure);
  src := replace(src, 'pack := intelligence.cause_pack(recs, dims, names, base);',
                      'pack := intelligence.cause_pack(recs, dims, names, base); extra := intelligence.cause_extra(p_tenant, p_metric, recs, dims, names);');
  src := replace(src, 'title text; pack jsonb;', 'title text; pack jsonb; extra jsonb;');
  src := replace(src, $a$from jsonb_array_elements_text(to_jsonb(spec) || coalesce(pack->'findings', '[]'::jsonb)) with ordinality$a$,
                      $a$from jsonb_array_elements_text(to_jsonb(spec) || coalesce(extra->'pairs', '[]'::jsonb) || coalesce(pack->'findings', '[]'::jsonb)) with ordinality$a$);
  src := replace(src, $a$    'steps', to_jsonb(steps));$a$, $a$    'steps', to_jsonb(steps), 'trend', extra->'trend', 'data_checks', coalesce(extra->'data_checks', '[]'::jsonb));$a$);
  if position('cause_extra' in src) = 0 or position('extra jsonb' in src) = 0 or position($a$extra->'pairs'$a$ in src) = 0 or position('data_checks' in src) = 0 then
    raise exception 'ops_causes extra patch did not apply'; end if;
  execute src;
end $mig$;

select cron.unschedule('ops-daily-snapshot') where exists (select 1 from cron.job where jobname = 'ops-daily-snapshot');
select cron.schedule('ops-daily-snapshot', '35 2 * * *', 'select intelligence.snapshot_ops()');
select intelligence.snapshot_ops();

revoke all on table intelligence.ops_daily from public, anon, authenticated;
revoke all on function intelligence.snapshot_ops(), intelligence.cause_extra(uuid, text, jsonb, text[], text[]), intelligence.ops_causes(uuid, text) from public, anon, authenticated;

-- 940b (applied): weeks built from generate_series(0, 7) (no date/int generate_series).
-- 940c (applied): cause_extra returns 'habit' (fields empty on 80%+ of all records); ops_causes drops the matching
--   "none has a ... set" findings, since the data check already explains them. Order age labels end in "old".
-- 940d (applied): fin_metrics adds dso_30 (snapshot DSO on the last 30 days of sales, as on the CEO view and in
--   benchmarks); the CFO view shows it with the 90-day DSO used in the cash cycle as its note.
-- 940e/940f (applied): first steps follow the findings: stuck orders say "everything is in stock: pack..." when
-- nothing is short; tickets drop "assign" when all are assigned and add "share the queue" when one person holds them
-- all; field jobs add "give every job a technician" and only mention the busiest technician when one is set.
