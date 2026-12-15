-- 6110 Pipeline Hygiene.
--
-- A weekly clean-up list for the sales pipeline, from what the CRM already holds (no AI, no new inputs). For every OPEN deal
-- (stage kind 'open') five things are checked:
--   stale        nothing has happened for longer than the stage's own limit (crm.stages.rot_days, 14 days when blank). "Something
--                happened" is the same rule the pipeline board uses (crm.deal_signals): the stage change, a finished activity, or
--                an activity a person created (automatic ones do not count)
--   no next step no open call, meeting, email or task is attached to the deal (notes are not a next step)
--   close date   expected_close is before today
--   no value     value is empty or zero
--   stuck        the deal has been in its stage longer than the company's median stay in that stage. The median comes from
--                completed stays in crm.deal_history over the last 365 days; it needs at least 5 completed stays, and a deal must
--                also have been there 7 days or more, so a one-day median does not flag everything
-- A deal can be snoozed for 1 to 90 days (analytics.hygiene_snoozes); a snoozed deal counts as clean until the date passes.
-- Score per owner = share of that person's open deals with none of the five problems (0 to 100). 80 and over is good,
-- 50 to 79 fair, under 50 poor. Deals with no owner are shown together as "Unassigned".
--
-- Overlap, checked and reused: crm.deal_signals (stale and next-step rule) and crm.stages.rot_days are reused as the definition
-- of stale; the rep scoreboard (5940) measures results (wins, win rate, margin, target pace), this measures upkeep, so it adds
-- no revenue numbers. The one-tap actions on the card use the existing CRM endpoints (mark lost = deal stage change with a lost
-- reason, set next task = a task activity); only "snooze" is new, because nothing in the CRM could hold it.
-- Owners, admins and accountants only (analytics.ceo_role). A weekly job (Mondays 09:02 UTC) tells owners once a week.

create table if not exists analytics.hygiene_snoozes (
  deal_id uuid primary key references crm.deals(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  until date not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists hygiene_snoozes_tenant on analytics.hygiene_snoozes (tenant_id, until);
alter table analytics.hygiene_snoozes enable row level security;
revoke all on analytics.hygiene_snoozes from public, anon, authenticated;

-- One row per open deal with its flags. No role check: callers are pipeline_hygiene and the weekly job.
create or replace function analytics.hyg_compute(p_tenant uuid, p_today date default current_date)
returns table (deal_id uuid, owner_id uuid, title text, stage_name text, lost_stage_id uuid, value numeric, expected_close date,
               idle_days int, rot_days int, days_in_stage int, stage_median numeric, snoozed boolean,
               f_stale boolean, f_no_next boolean, f_close_past boolean, f_no_value boolean, f_stuck boolean)
language sql stable security definer set search_path to '' as $$
  with med as (
    select h.to_stage_id stage_id, count(*) n,
           percentile_cont(0.5) within group (order by extract(epoch from (h.leave_at - h.changed_at)) / 86400.0) m
      from (select x.to_stage_id, x.changed_at, lead(x.changed_at) over (partition by x.deal_id order by x.changed_at, x.id) leave_at
              from crm.deal_history x where x.tenant_id = p_tenant and x.to_stage_id is not null) h
     where h.leave_at is not null and h.leave_at > p_today - 365
     group by h.to_stage_id),
  base as (
    select d.id, d.owner_id, d.title, s.name sname, d.value, d.expected_close,
           coalesce(s.rot_days, 14) rot,
           (select s2.id from crm.stages s2 where s2.pipeline_id = s.pipeline_id and s2.kind = 'lost' order by s2.position limit 1) lost_id,
           greatest(d.stage_changed_at, t.touch) last_touch,
           (p_today - d.stage_changed_at::date) in_stage,
           exists (select 1 from crm.activities a where a.deal_id = d.id and a.tenant_id = p_tenant
                    and a.done_at is null and a.kind <> 'note') has_next,
           (z.deal_id is not null) snz,
           case when med.n >= 5 then med.m end mdn
      from crm.deals d
      join crm.stages s on s.id = d.stage_id and s.kind = 'open'
      left join med on med.stage_id = d.stage_id
      left join analytics.hygiene_snoozes z on z.deal_id = d.id and z.until >= p_today
      left join lateral (select max(greatest(a.done_at, case when a.automation_id is null then a.created_at end)) touch
                           from crm.activities a where a.deal_id = d.id and a.tenant_id = p_tenant) t on true
     where d.tenant_id = p_tenant)
  select b.id, b.owner_id, b.title, b.sname, b.lost_id, b.value, b.expected_close,
         greatest(p_today - b.last_touch::date, 0), b.rot, greatest(b.in_stage, 0),
         case when b.mdn is not null then round(b.mdn::numeric, 1) end, b.snz,
         not b.snz and (p_today - b.last_touch::date) > b.rot,
         not b.snz and not b.has_next,
         not b.snz and b.expected_close is not null and b.expected_close < p_today,
         not b.snz and coalesce(b.value, 0) <= 0,
         not b.snz and b.mdn is not null and b.in_stage >= 7 and b.in_stage > b.mdn
    from base b
$$;

-- What the card calls.
create or replace function analytics.pipeline_hygiene(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  with c as (
    select c.*, (c.f_stale or c.f_no_next or c.f_close_past or c.f_no_value or c.f_stuck) bad,
           (c.f_stale::int + c.f_no_next::int + c.f_close_past::int + c.f_no_value::int + c.f_stuck::int) nflags
      from analytics.hyg_compute(p_tenant, current_date) c),
  o as (
    select c.owner_id, u.email, count(*)::int open_deals, count(*) filter (where c.bad)::int flagged,
           count(*) filter (where c.f_stale)::int stale, count(*) filter (where c.f_no_next)::int no_next,
           count(*) filter (where c.f_close_past)::int close_past, count(*) filter (where c.f_no_value)::int no_value,
           count(*) filter (where c.f_stuck)::int stuck, coalesce(sum(c.value) filter (where c.bad), 0) value_flagged
      from c left join auth.users u on u.id = c.owner_id group by c.owner_id, u.email),
  top as (
    select c.*, u.email from c left join auth.users u on u.id = c.owner_id
     where c.bad order by c.nflags desc, coalesce(c.value, 0) desc, c.idle_days desc, c.deal_id limit 30)
  select jsonb_build_object(
    'today', current_date,
    'totals', (select jsonb_build_object(
        'open_deals', coalesce(sum(open_deals), 0), 'flagged', coalesce(sum(flagged), 0),
        'clean', coalesce(sum(open_deals - flagged), 0),
        'score', case when sum(open_deals) > 0 then round(100.0 * sum(open_deals - flagged) / sum(open_deals)) end,
        'value_flagged', round(coalesce(sum(value_flagged), 0), 2),
        'stale', coalesce(sum(stale), 0), 'no_next', coalesce(sum(no_next), 0), 'close_past', coalesce(sum(close_past), 0),
        'no_value', coalesce(sum(no_value), 0), 'stuck', coalesce(sum(stuck), 0),
        'snoozed', (select count(*) from c where snoozed)) from o),
    'owners', coalesce((select jsonb_agg(jsonb_build_object(
        'user_id', owner_id, 'email', email, 'open_deals', open_deals, 'flagged', flagged, 'clean', open_deals - flagged,
        'score', round(100.0 * (open_deals - flagged) / open_deals),
        'status', case when 100.0 * (open_deals - flagged) / open_deals >= 80 then 'good'
                       when 100.0 * (open_deals - flagged) / open_deals >= 50 then 'fair' else 'poor' end,
        'stale', stale, 'no_next', no_next, 'close_past', close_past, 'no_value', no_value, 'stuck', stuck,
        'value_flagged', round(value_flagged, 2))
        order by (open_deals - flagged)::numeric / open_deals, open_deals desc, email nulls last) from o), '[]'::jsonb),
    'deals', coalesce((select jsonb_agg(jsonb_build_object(
        'id', deal_id, 'title', title, 'owner_id', owner_id, 'owner_email', email, 'stage', stage_name, 'lost_stage_id', lost_stage_id,
        'value', value, 'expected_close', expected_close, 'idle_days', idle_days, 'rot_days', rot_days,
        'days_in_stage', days_in_stage, 'stage_median_days', stage_median,
        'flags', to_jsonb(array_remove(array[
            case when f_stale then 'stale' end, case when f_no_next then 'no_next' end,
            case when f_close_past then 'close_past' end, case when f_no_value then 'no_value' end,
            case when f_stuck then 'stuck' end], null)))
        order by nflags desc, coalesce(value, 0) desc, idle_days desc, deal_id) from top), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

-- One-tap snooze: hide one deal from the list for 1 to 90 days.
create or replace function analytics.pipeline_hygiene_snooze(p_tenant uuid, p_deal uuid, p_days int default 7)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_until date;
begin
  perform analytics.ceo_role(p_tenant);
  if p_days is null or p_days < 1 or p_days > 90 then
    raise exception 'Snooze for 1 to 90 days';
  end if;
  if not exists (select 1 from crm.deals d join crm.stages s on s.id = d.stage_id
                  where d.id = p_deal and d.tenant_id = p_tenant and s.kind = 'open') then
    raise exception 'Deal not found';
  end if;
  v_until := current_date + p_days;
  insert into analytics.hygiene_snoozes (deal_id, tenant_id, until, created_by)
    values (p_deal, p_tenant, v_until, auth.uid())
  on conflict (deal_id) do update set until = excluded.until, created_by = excluded.created_by, created_at = now();
  return jsonb_build_object('deal_id', p_deal, 'until', v_until);
end $$;

-- Weekly: one note per owner per ISO week when 3 or more open deals need attention.
create or replace function analytics.pipeline_hygiene_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare
  t record; n int := 0; k int; failed int := 0; v_open int; v_bad int; v_stale int; v_next int;
  v_week text := to_char(current_date, 'IYYY-"W"IW');
begin
  for t in select distinct d.tenant_id from crm.deals d join crm.stages s on s.id = d.stage_id and s.kind = 'open' loop
    begin
      select count(*)::int, count(*) filter (where f_stale or f_no_next or f_close_past or f_no_value or f_stuck)::int,
             count(*) filter (where f_stale)::int, count(*) filter (where f_no_next)::int
        into v_open, v_bad, v_stale, v_next
        from analytics.hyg_compute(t.tenant_id, current_date);
      if v_bad >= 3 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id,
               v_bad || ' of your ' || v_open || ' open deals need a clean-up',
               left(v_stale || ' with no activity for too long, ' || v_next || ' with no next step. Pipeline cleanliness '
                    || round(100.0 * (v_open - v_bad) / v_open) || '%. Open the pipeline hygiene card to fix them.', 2000),
               '/dashboard/crm#pipeline-hygiene', 'pipehygiene:' || v_week, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      failed := failed + 1;
      raise warning 'pipeline_hygiene_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'pipeline_hygiene_notify_all: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.hyg_compute(uuid, date), analytics.pipeline_hygiene_notify_all() from public, anon, authenticated;
revoke all on function analytics.pipeline_hygiene(uuid), analytics.pipeline_hygiene_snooze(uuid, uuid, int) from public, anon;
grant execute on function analytics.pipeline_hygiene(uuid), analytics.pipeline_hygiene_snooze(uuid, uuid, int) to authenticated;

select cron.schedule('pipeline-hygiene-weekly', '2 9 * * 1', 'select analytics.pipeline_hygiene_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'pipeline-hygiene-weekly');
