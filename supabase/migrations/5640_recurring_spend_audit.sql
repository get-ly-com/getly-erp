-- 5640 Recurring spend audit.
--
-- Supplier bills (accounting.bills, one vendor over and over) and expenses (accounting.expenses, same description
-- over and over once the month and year are stripped out, e.g. "Warehouse rent - August") that keep coming back on
-- a rhythm are almost always subscriptions, rent or service contracts. This finds them, names the rhythm (weekly,
-- every two weeks, monthly, quarterly, yearly), works out the cost for a year, shows how much each one has crept up
-- since it was first seen, and lets the owner flag one "cancel" or "keep". A daily check warns the owners when a
-- flagged-to-cancel item is billed again, or when a repeating cost steps up by 10% or more. Rules only, no AI.
--
-- A repeating item needs: at least 3 dates (2 for a yearly one), a median gap that sits in a known rhythm band,
-- at least 60% of the gaps within 25% of that median, and at least 70% of the amounts within half to double the
-- median amount (so a supplier you simply buy different things from does not count).

create table if not exists analytics.spend_flags (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  item_key text not null check (item_key ~ '^(bill|exp):.{1,200}$'),
  label text not null,
  decision text not null check (decision in ('cancel', 'keep')),
  note text,
  amount_at_flag numeric,
  decided_by uuid not null,
  decided_at timestamptz not null default now(),
  primary key (tenant_id, item_key)
);
alter table analytics.spend_flags enable row level security;
revoke all on analytics.spend_flags from public, anon, authenticated;

-- The detector. No access check of its own: only the two checked functions below and the daily job call it.
create or replace function analytics.spend_scan(p_tenant uuid, p_months int default 18)
returns jsonb language sql stable security definer set search_path to '' as $$
  with raw as (
    select 'bill:' || b.vendor_id::text as k, 'bill'::text as src, v.name as label, b.bill_date as d,
           coalesce(nullif(b.base_amount, 0), b.amount * b.exchange_rate) as amt
      from accounting.bills b join accounting.vendors v on v.id = b.vendor_id and v.tenant_id = b.tenant_id
     where b.tenant_id = p_tenant and b.status not in ('void', 'draft')
       and b.bill_date >= current_date - make_interval(months => p_months)
    union all
    select 'exp:' || n.norm, 'expense', initcap(n.norm), e.expense_date, e.amount
      from accounting.expenses e
      cross join lateral (select btrim(regexp_replace(regexp_replace(regexp_replace(lower(coalesce(e.description, '')),
        '\y(january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec|q[1-4])\y|[0-9]+', ' ', 'g'),
        '[^[:alpha:][:space:]]+', ' ', 'g'), '\s+', ' ', 'g')) as norm) n
     where e.tenant_id = p_tenant and e.expense_date is not null and length(n.norm) >= 3
       and e.expense_date >= current_date - make_interval(months => p_months)
  ),
  days as (select k, src, max(label) as label, d, sum(amt) as amt from raw where amt > 0 group by k, src, d),
  seq as (select days.*, d - lag(d) over (partition by k order by d) as gap from days),
  g as (
    select k, src, max(label) as label, count(*) as n, min(d) as first_d, max(d) as last_d,
           percentile_cont(0.5) within group (order by gap) as med_gap,
           percentile_cont(0.5) within group (order by amt) as med_amt,
           (array_agg(amt order by d))[1] as first_amt,
           (array_agg(amt order by d desc))[1] as last_amt,
           (array_agg(amt order by d desc))[2] as prev_amt
      from seq group by k, src having count(*) >= 2
  ),
  c as (
    select g.*,
      case when med_gap between 6 and 8 then 'weekly' when med_gap between 13 and 16 then 'every 2 weeks'
           when med_gap between 26 and 35 then 'monthly' when med_gap between 80 and 100 then 'quarterly'
           when med_gap between 350 and 380 then 'yearly' end as cadence,
      (select count(*) from seq s where s.k = g.k and s.gap between 0.75 * g.med_gap and 1.25 * g.med_gap)::numeric / (g.n - 1) as gap_share,
      (select count(*) from seq s where s.k = g.k and s.amt between 0.5 * g.med_amt and 2 * g.med_amt)::numeric / g.n as amt_share
      from g where med_gap is not null
  ),
  r as (
    select c.*, case cadence when 'weekly' then 52 when 'every 2 weeks' then 26 when 'monthly' then 12 when 'quarterly' then 4 else 1 end as per_year,
           round(med_gap)::int as gap_days
      from c
     where cadence is not null and gap_share >= 0.6 and amt_share >= 0.7
       and n >= case cadence when 'yearly' then 2 when 'monthly' then 3 when 'quarterly' then 3 else 4 end
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'key', r.k, 'source', r.src, 'label', r.label, 'cadence', r.cadence, 'count', r.n,
    'first_seen', r.first_d, 'last_seen', r.last_d, 'next_expected', r.last_d + r.gap_days,
    'first_amount', round(r.first_amt, 2), 'last_amount', round(r.last_amt, 2),
    'per_year', round(r.last_amt * r.per_year, 2),
    'since_first_pct', case when r.first_amt > 0 then round((r.last_amt / r.first_amt - 1) * 100, 1) end,
    'last_step_pct', case when r.prev_amt > 0 then round((r.last_amt / r.prev_amt - 1) * 100, 1) end,
    'extra_per_year', round((r.last_amt - r.first_amt) * r.per_year, 2),
    'active', r.last_d >= current_date - 2 * r.gap_days,
    'scheduled', r.src = 'bill' and exists (select 1 from accounting.recurring_bills rb
                   where rb.tenant_id = p_tenant and rb.vendor_id = substr(r.k, 6)::uuid and rb.is_active),
    'decision', f.decision, 'note', f.note, 'decided_at', f.decided_at,
    'still_paying', f.decision = 'cancel' and r.last_d > f.decided_at::date
  ) order by (r.last_d >= current_date - 2 * r.gap_days) desc, r.last_amt * r.per_year desc), '[]'::jsonb)
  from r left join analytics.spend_flags f on f.tenant_id = p_tenant and f.item_key = r.k
$$;

create or replace function analytics.spend_audit(p_tenant uuid, p_months int default 18)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_items jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  if p_months not between 6 and 36 then raise exception 'Look back between 6 and 36 months' using errcode = '22023'; end if;
  v_items := analytics.spend_scan(p_tenant, p_months);
  return jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'months', p_months, 'items', v_items,
    'summary', (select jsonb_build_object(
      'items', count(*) filter (where (i->>'active')::boolean),
      'stopped', count(*) filter (where not (i->>'active')::boolean),
      'per_year', coalesce(sum((i->>'per_year')::numeric) filter (where (i->>'active')::boolean), 0),
      'creeping', count(*) filter (where (i->>'active')::boolean and (i->>'since_first_pct')::numeric >= 10),
      'creep_per_year', coalesce(sum((i->>'extra_per_year')::numeric) filter (where (i->>'active')::boolean and (i->>'extra_per_year')::numeric > 0), 0),
      'flagged', count(*) filter (where (i->>'active')::boolean and i->>'decision' = 'cancel'),
      'flagged_per_year', coalesce(sum((i->>'per_year')::numeric) filter (where (i->>'active')::boolean and i->>'decision' = 'cancel'), 0),
      'still_paying', count(*) filter (where (i->>'still_paying')::boolean))
      from jsonb_array_elements(v_items) i));
end $$;

-- cancel / keep / clear one repeating item. The key must be one the detector actually sees for this company.
create or replace function analytics.spend_flag(p_tenant uuid, p_key text, p_decision text, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare it jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  if p_decision not in ('cancel', 'keep', 'clear') then raise exception 'Pick cancel, keep or clear' using errcode = '22023'; end if;
  if p_decision = 'clear' then
    delete from analytics.spend_flags where tenant_id = p_tenant and item_key = p_key;
  else
    select i into it from jsonb_array_elements(analytics.spend_scan(p_tenant, 18)) i where i->>'key' = p_key;
    if it is null then raise exception 'That is not a repeating cost we can see' using errcode = 'P0002'; end if;
    insert into analytics.spend_flags (tenant_id, item_key, label, decision, note, amount_at_flag, decided_by)
    values (p_tenant, p_key, it->>'label', p_decision, left(nullif(btrim(p_note), ''), 500), (it->>'last_amount')::numeric, (select auth.uid()))
    on conflict (tenant_id, item_key) do update set decision = excluded.decision, note = excluded.note,
      amount_at_flag = excluded.amount_at_flag, decided_by = excluded.decided_by, decided_at = now();
  end if;
  return analytics.spend_audit(p_tenant);
end $$;

-- Daily: tell the owners when something they flagged to cancel was billed again, or a repeating cost jumped 10%+.
create or replace function analytics.spend_audit_warn_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; it jsonb; n int := 0; v_base text;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from accounting.bills b where b.tenant_id = m.tenant_id)
            or exists (select 1 from accounting.expenses e where e.tenant_id = m.tenant_id))
  loop
    begin
      v_base := coalesce(accounting.base_currency(t.tenant_id), '');
      for it in select i from jsonb_array_elements(analytics.spend_scan(t.tenant_id, 18)) i
                 where (i->>'active')::boolean and ((i->>'still_paying')::boolean
                    or ((i->>'last_step_pct')::numeric >= 10 and (i->>'last_seen')::date >= current_date - 35))
      loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
          case when (it->>'still_paying')::boolean then 'Billed again: ' || (it->>'label') || ' (you flagged it to cancel)'
               else 'Price went up: ' || (it->>'label') || ' +' || (it->>'last_step_pct') || '%' end,
          case when (it->>'still_paying')::boolean
               then 'Last charge ' || (it->>'last_amount') || ' ' || v_base || ' on ' || to_char((it->>'last_seen')::date, 'FMDD Mon')
                    || ', after you flagged it on ' || to_char((it->>'decided_at')::timestamptz, 'FMDD Mon') || '. About ' || (it->>'per_year') || ' ' || v_base || ' a year.'
               else 'Now ' || (it->>'last_amount') || ' ' || v_base || ' ' || (it->>'cadence') || ' (was ' || (it->>'first_amount')
                    || ' when first seen). About ' || (it->>'per_year') || ' ' || v_base || ' a year.' end,
          '/dashboard/analytics/ceo#spend',
          'spend:' || (it->>'key') || ':' || (it->>'last_seen') || case when (it->>'still_paying')::boolean then ':c' else ':p' end, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.spend_scan(uuid, int), analytics.spend_audit_warn_all() from public, anon, authenticated;
revoke all on function analytics.spend_audit(uuid, int), analytics.spend_flag(uuid, text, text, text) from public, anon;
grant execute on function analytics.spend_audit(uuid, int), analytics.spend_flag(uuid, text, text, text) to authenticated;

select cron.schedule('spend-audit-daily', '30 6 * * *', 'select analytics.spend_audit_warn_all()')
 where not exists (select 1 from cron.job where jobname = 'spend-audit-daily');
