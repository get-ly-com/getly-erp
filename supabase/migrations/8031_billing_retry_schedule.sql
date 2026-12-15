-- 8031 Payment retry schedule.
--
-- When a subscription bill is not paid, most businesses try again on a fixed rhythm: a reminder the day after, another
-- try a few days later, a phone call, then pause the service. billing.dunning_list (link at dunning_days, call at +7,
-- pause at +21) already lists late bills with one fixed rhythm. This lets each company set its own rhythm and keeps a
-- record of every try, so nobody forgets one and everyone can see what was done.
--
--   schedule   billing.retry_schedules: up to 8 steps, each "N days after the due date: send a reminder / try the saved
--              card again / call the customer / pause the subscription". Default: 1 reminder, 3 card, 7 call, 14 pause.
--   plan       every unpaid subscription invoice past its due date (the same join as billing.dunning_list:
--              billing.subscription_invoices + accounting.invoices sent / partial), with each step's due date and what
--              was recorded for it. The next open step is the one to do.
--   record     billing.retry_attempts: one row per invoice and step: done (tried, still unpaid), paid, skipped, with a note.
--   daily job  opens the steps that fell due today (outcome 'due') and tells owners once per invoice and step.
-- It never charges a card or pauses a subscription by itself: the people doing the step record it here. Rules only, no AI.
-- Needs 8030 (billing.g8030_require_manager).

create table if not exists billing.retry_schedules (
  tenant_id   uuid primary key references public.tenants(id) on delete cascade,
  enabled     boolean not null default true,
  steps       jsonb not null default '[{"day":1,"action":"remind"},{"day":3,"action":"card"},{"day":7,"action":"call"},{"day":14,"action":"pause"}]'::jsonb
              check (jsonb_typeof(steps) = 'array' and jsonb_array_length(steps) between 1 and 8),
  updated_by  uuid references auth.users(id) on delete set null,
  updated_at  timestamptz not null default now()
);
alter table billing.retry_schedules enable row level security;
revoke all on billing.retry_schedules from public, anon, authenticated;

create table if not exists billing.retry_attempts (
  id               uuid primary key default gen_random_uuid(),
  tenant_id        uuid not null references public.tenants(id) on delete cascade,
  invoice_id       uuid not null references accounting.invoices(id) on delete cascade,
  subscription_id  uuid references billing.subscriptions(id) on delete set null,
  step_no          int not null check (step_no between 1 and 8),
  action           text not null check (action in ('remind', 'card', 'call', 'pause')),
  due_on           date not null,
  outcome          text not null default 'due' check (outcome in ('due', 'done', 'paid', 'skipped')),
  note             text check (note is null or length(note) <= 1000),
  done_by          uuid references auth.users(id) on delete set null,
  done_at          timestamptz,
  created_at       timestamptz not null default now(),
  unique (invoice_id, step_no)
);
create index if not exists ix_retry_attempts_tenant on billing.retry_attempts (tenant_id, due_on desc);
alter table billing.retry_attempts enable row level security;
revoke all on billing.retry_attempts from public, anon, authenticated;
drop policy if exists retry_attempts_read on billing.retry_attempts;
create policy retry_attempts_read on billing.retry_attempts for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = retry_attempts.tenant_id and m.user_id = auth.uid()));
drop policy if exists retry_schedules_read on billing.retry_schedules;
create policy retry_schedules_read on billing.retry_schedules for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = retry_schedules.tenant_id and m.user_id = auth.uid()));
grant select on billing.retry_attempts, billing.retry_schedules to authenticated;

create or replace function billing.r8031_steps(p_tenant uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce((select steps from billing.retry_schedules where tenant_id = p_tenant),
    '[{"day":1,"action":"remind"},{"day":3,"action":"card"},{"day":7,"action":"call"},{"day":14,"action":"pause"}]'::jsonb);
$$;

create or replace function billing.r8031_get(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform billing.require_reader(p_tenant);
  return jsonb_build_object('enabled', coalesce((select enabled from billing.retry_schedules where tenant_id = p_tenant), true),
                            'steps', billing.r8031_steps(p_tenant),
                            'is_default', not exists (select 1 from billing.retry_schedules where tenant_id = p_tenant));
end $$;

create or replace function billing.r8031_save(p_tenant uuid, p_enabled boolean, p_steps jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_clean jsonb; v_bad int;
begin
  perform billing.g8030_require_manager(p_tenant);
  if p_steps is null or jsonb_typeof(p_steps) <> 'array' or jsonb_array_length(p_steps) not between 1 and 8 then
    raise exception 'Add between 1 and 8 steps';
  end if;
  select count(*) into v_bad from jsonb_array_elements(p_steps) x
   where coalesce(x->>'action', '') not in ('remind', 'card', 'call', 'pause')
      or coalesce(x->>'day', '') !~ '^\d{1,3}$' or (x->>'day')::int not between 0 and 365;
  if v_bad > 0 then raise exception 'Each step needs a day between 0 and 365 and an action'; end if;
  if (select count(distinct (x->>'day')::int) from jsonb_array_elements(p_steps) x) <> jsonb_array_length(p_steps) then
    raise exception 'Two steps fall on the same day. Give each step its own day.';
  end if;
  select jsonb_agg(jsonb_build_object('day', (x->>'day')::int, 'action', x->>'action') order by (x->>'day')::int)
    into v_clean from jsonb_array_elements(p_steps) x;
  insert into billing.retry_schedules (tenant_id, enabled, steps, updated_by, updated_at)
  values (p_tenant, coalesce(p_enabled, true), v_clean, auth.uid(), now())
  on conflict (tenant_id) do update set enabled = excluded.enabled, steps = excluded.steps,
                                        updated_by = excluded.updated_by, updated_at = now();
  return billing.r8031_get(p_tenant);
end $$;

-- One row per late subscription invoice and schedule step. No role check (callers do it).
create or replace function billing.r8031_compute(p_tenant uuid, p_today date default current_date)
returns table (invoice_id uuid, invoice_number text, subscription_id uuid, sub_number text, customer_name text,
               currency text, balance numeric, due_date date, days_late int, step_no int, action text, step_due date,
               outcome text, note text, done_at timestamptz)
language sql stable security definer set search_path to '' as $$
  with late as (
    select distinct on (i.id) i.id, i.invoice_number, i.currency, i.due_date, s.id sid, s.number snum, c.name cname,
           i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) bal
      from billing.subscription_invoices si
      join accounting.invoices i on i.id = si.invoice_id and i.tenant_id = p_tenant
      join billing.subscriptions s on s.id = si.subscription_id and s.tenant_id = p_tenant
      left join accounting.customers c on c.id = s.customer_id
     where si.tenant_id = p_tenant and i.status in ('sent', 'partial') and i.due_date < p_today
       and i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0) > 0
     order by i.id),
  st as (
    select (x.o)::int n, (x.v->>'day')::int d, x.v->>'action' act
      from jsonb_array_elements(billing.r8031_steps(p_tenant)) with ordinality x(v, o))
  select l.id, l.invoice_number::text, l.sid, 'SUB-' || lpad(l.snum::text, 4, '0'), l.cname::text, l.currency::text,
         round(l.bal, 2), l.due_date, (p_today - l.due_date)::int, st.n, st.act, l.due_date + st.d,
         coalesce(a.outcome, case when l.due_date + st.d <= p_today then 'due' else 'later' end), a.note, a.done_at
    from late l cross join st
    left join billing.retry_attempts a on a.invoice_id = l.id and a.step_no = st.n and a.tenant_id = p_tenant;
$$;

create or replace function billing.r8031_plan(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb;
begin
  perform billing.require_reader(p_tenant);
  with r as (select * from billing.r8031_compute(p_tenant, current_date)),
  inv as (
    select r.invoice_id, min(r.invoice_number) num, min(r.sub_number) sub, min(r.customer_name) cust, min(r.currency) cur,
           max(r.balance) bal, min(r.due_date) due, max(r.days_late) late,
           jsonb_agg(jsonb_build_object('step', r.step_no, 'action', r.action, 'due_on', r.step_due, 'outcome', r.outcome,
                     'note', r.note, 'done_at', r.done_at) order by r.step_no) steps,
           (array_agg(r.step_no order by r.step_no) filter (where r.outcome in ('due', 'later')))[1] next_step,
           bool_or(r.outcome = 'due') has_due
      from r group by r.invoice_id)
  select jsonb_build_object(
      'as_of', current_date,
      'late_invoices', count(*), 'steps_due', coalesce(sum(case when has_due then 1 else 0 end), 0),
      'invoices', coalesce(jsonb_agg(jsonb_build_object('invoice_id', invoice_id, 'invoice_number', num, 'subscription', sub,
          'customer_name', cust, 'currency', cur, 'balance', bal, 'due_date', due, 'days_late', late,
          'next_step', next_step, 'has_due', has_due, 'steps', steps) order by has_due desc, late desc), '[]'::jsonb))
    into v from inv;
  return v || jsonb_build_object('schedule', billing.r8031_get(p_tenant));
end $$;

create or replace function billing.r8031_record(p_tenant uuid, p_invoice uuid, p_step int, p_outcome text, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare r record;
begin
  perform billing.g8030_require_manager(p_tenant);
  if p_outcome not in ('done', 'paid', 'skipped') then raise exception 'Pick what happened: tried, paid or skipped'; end if;
  select * into r from billing.r8031_compute(p_tenant, current_date) c where c.invoice_id = p_invoice and c.step_no = p_step;
  if not found then raise exception 'That bill is not late any more, or the step is not in the schedule'; end if;
  insert into billing.retry_attempts (tenant_id, invoice_id, subscription_id, step_no, action, due_on, outcome, note, done_by, done_at)
  values (p_tenant, p_invoice, r.subscription_id, p_step, r.action, r.step_due, p_outcome, left(nullif(btrim(p_note), ''), 1000),
          auth.uid(), now())
  on conflict (invoice_id, step_no) do update set outcome = excluded.outcome, note = excluded.note,
     done_by = excluded.done_by, done_at = excluded.done_at;
  return jsonb_build_object('invoice_id', p_invoice, 'step', p_step, 'outcome', p_outcome);
end $$;

-- Daily: open steps that fell due and tell owners once per invoice and step.
create or replace function billing.r8031_tick()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; n int := 0; k int; failed int := 0;
begin
  for t in select distinct si.tenant_id from billing.subscription_invoices si
            where not exists (select 1 from billing.retry_schedules rs where rs.tenant_id = si.tenant_id and not rs.enabled) loop
    begin
      insert into billing.retry_attempts (tenant_id, invoice_id, subscription_id, step_no, action, due_on, outcome)
      select t.tenant_id, c.invoice_id, c.subscription_id, c.step_no, c.action, c.step_due, 'due'
        from billing.r8031_compute(t.tenant_id, current_date) c
       where c.outcome = 'due'
      on conflict (invoice_id, step_no) do nothing;
      get diagnostics k = row_count;
      if k > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, m.user_id, 'Late subscription bills: ' || k || ' step' || case when k = 1 then '' else 's' end || ' to do',
               k || ' payment follow-up step' || case when k = 1 then ' is' else 's are' end
                 || ' due today on your retry schedule. Open the list to see who to remind, call or pause.',
               '/dashboard/subscriptions/retries', 'retry8031:' || current_date, 'insights'
          from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
        on conflict do nothing;
      end if;
      n := n + k;
    exception when others then
      failed := failed + 1;
      raise warning 'r8031_tick: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'r8031_tick: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function billing.r8031_steps(uuid), billing.r8031_compute(uuid, date), billing.r8031_tick() from public, anon, authenticated;
revoke all on function billing.r8031_get(uuid), billing.r8031_save(uuid, boolean, jsonb), billing.r8031_plan(uuid),
  billing.r8031_record(uuid, uuid, int, text, text) from public, anon;
grant execute on function billing.r8031_get(uuid), billing.r8031_save(uuid, boolean, jsonb), billing.r8031_plan(uuid),
  billing.r8031_record(uuid, uuid, int, text, text) to authenticated;

select cron.schedule('billing-retry-daily', '23 7 * * *', 'select billing.r8031_tick()')
 where not exists (select 1 from cron.job where jobname = 'billing-retry-daily');
