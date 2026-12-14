-- 5650 Owner's weekly letter.
--
-- Every Monday each company with an owner gets one plain-English letter, written by rules from numbers the
-- system already keeps. No AI, nothing typed in by anyone:
--   * the daily snapshot (intelligence.company_snapshots): this week's numbers against the snapshot a week earlier
--   * overdue invoices (accounting.invoices) for who to chase
--   * cash weather (5430) and the decision diary (5500) when they exist; the letter skips them when they don't
-- A letter has three numbers that matter, what changed since last week, and up to three things to do.
-- Letters are kept (analytics.weekly_letters) so past weeks can be read. The owner is told through
-- crm.notifications, which is the existing path into the messaging hub (core.msg_*, rule 'staff.notification');
-- it only goes out by email/WhatsApp for companies that have switched that rule on. Nothing is sent from here.

create table if not exists analytics.weekly_letters (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  week_start date not null,                      -- the Monday the letter is for
  as_of date not null,                           -- date of the snapshot the numbers come from
  headline text not null,
  subject text not null,
  body text not null,                            -- the whole letter as plain text (for email / copy)
  sections jsonb not null,                       -- {currency, stale, numbers[], changes[], todo[]}
  created_at timestamptz not null default now(),
  unique (tenant_id, week_start)
);
create index if not exists weekly_letters_idx on analytics.weekly_letters (tenant_id, week_start desc);
alter table analytics.weekly_letters enable row level security;
revoke all on analytics.weekly_letters from public, anon, authenticated;

create or replace function analytics.letter_money(p_n numeric, p_cur text)
returns text language sql immutable set search_path to '' as $$
  select case when p_n is null then 'n/a'
    else (case when p_n < 0 then '-' else '' end) || to_char(abs(round(p_n)), 'FM999G999G999G999G990') || ' ' || coalesce(p_cur, '') end
$$;

-- The letter itself. No role check: callers are analytics.letter_write (cron and the owner's button).
create or replace function analytics.letter_build(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  cur record; prv record; v_cur text; v_name text; v_stale boolean;
  c jsonb; p jsonb;
  v_numbers jsonb := '[]'::jsonb; v_changes jsonb := '[]'::jsonb; v_todo jsonb := '[]'::jsonb;
  m record; v_c numeric; v_p numeric; v_pct numeric; v_txt text; v_tone text;
  v_third text; v_headline text; v_over record; v_n int; v_cw jsonb; v_due int; v_body text; v_x jsonb;
begin
  select s.snapshot_date, s.metrics into cur from intelligence.company_snapshots s
   where s.company_id = p_tenant order by s.snapshot_date desc limit 1;
  if not found then return null; end if;
  select s.snapshot_date, s.metrics into prv from intelligence.company_snapshots s
   where s.company_id = p_tenant and s.snapshot_date <= cur.snapshot_date - 6 order by s.snapshot_date desc limit 1;

  c := coalesce(cur.metrics, '{}'::jsonb);
  p := case when prv.snapshot_date is null then null else coalesce(prv.metrics, '{}'::jsonb) end;
  v_cur := accounting.base_currency(p_tenant);
  select t.name into v_name from public.tenants t where t.id = p_tenant;
  v_stale := cur.snapshot_date < current_date - 10;

  -- What changed: every number that moved enough to matter, bad news first
  for m in
    select * from (values
      ('revenue_30d', 'Sales, last 30 days', true, 'up'),
      ('net_profit_30d', 'Profit, last 30 days', true, 'up'),
      ('expenses_30d', 'Costs, last 30 days', true, 'down'),
      ('cash_balance', 'Cash in the bank', true, 'up'),
      ('ar_overdue', 'Overdue from customers', true, 'down'),
      ('ap_overdue', 'Overdue to suppliers', true, 'down'),
      ('dso_days', 'Days to get paid', false, 'down')
    ) as k(key, label, money, good)
  loop
    v_c := (c->>m.key)::numeric;
    v_p := case when p is null then null else (p->>m.key)::numeric end;
    continue when v_c is null or v_p is null or v_c = v_p;
    -- small wobble is not news: money must move 10%, days to get paid by 5 days
    continue when case when m.money then abs(v_c - v_p) < greatest(abs(v_p) * 0.10, 1) else abs(v_c - v_p) < 5 end;
    v_pct := case when v_p = 0 then null else round(100 * (v_c - v_p) / abs(v_p)) end;
    v_tone := case when (v_c > v_p) = (m.good = 'up') then 'good' else 'bad' end;
    v_txt := m.label || ' is ' || case when m.money then analytics.letter_money(v_c, v_cur) else round(v_c)::text || ' days' end
      || ', ' || case when v_c > v_p then 'up' else 'down' end
      || coalesce(' ' || abs(v_pct)::text || '%', '') || ' from '
      || case when m.money then analytics.letter_money(v_p, v_cur) else round(v_p)::text || ' days' end || ' a week ago.';
    v_changes := v_changes || jsonb_build_object('key', m.key, 'text', v_txt, 'tone', v_tone,
      'weight', coalesce(abs(v_pct), 1000));
  end loop;
  select coalesce(jsonb_agg(z.j - 'weight' order by (z.j->>'tone') = 'good', (z.j->>'weight')::numeric desc), '[]'::jsonb) into v_changes
    from (select e.j from jsonb_array_elements(v_changes) as e(j) order by (e.j->>'tone') = 'good', (e.j->>'weight')::numeric desc limit 4) z;

  -- The three numbers that matter: cash, profit, and the one that needs you most (overdue money, else sales)
  v_third := case when coalesce((c->>'ar_overdue')::numeric, 0) > 0 then 'ar_overdue' else 'revenue_30d' end;
  for m in
    select * from (values
      (1, 'cash_balance', 'Cash in the bank', 'up'),
      (2, 'net_profit_30d', 'Profit, last 30 days', 'up'),
      (3, v_third, case when v_third = 'ar_overdue' then 'Overdue from customers' else 'Sales, last 30 days' end,
          case when v_third = 'ar_overdue' then 'down' else 'up' end)
    ) as k(ord, key, label, good)
    order by k.ord
  loop
    v_c := (c->>m.key)::numeric;
    v_p := case when p is null then null else (p->>m.key)::numeric end;
    v_numbers := v_numbers || jsonb_build_object('key', m.key, 'label', m.label, 'value', v_c, 'prev', v_p,
      'text', analytics.letter_money(v_c, v_cur),
      'tone', case when v_c is null or v_p is null or v_c = v_p then 'flat' when (v_c > v_p) = (m.good = 'up') then 'good' else 'bad' end,
      'vs', case when v_p is null then 'no number from a week ago yet' else 'a week ago: ' || analytics.letter_money(v_p, v_cur) end);
  end loop;

  -- What to do, most urgent first (p = priority, lower is more urgent); the top three are kept
  if coalesce((c->>'cash_balance')::numeric, 0) < 0 then
    v_todo := v_todo || jsonb_build_object('p', 1, 'link', '/dashboard/accounting/invoices',
      'text', 'Cash is below zero (' || analytics.letter_money((c->>'cash_balance')::numeric, v_cur)
        || '). Collect what customers owe you first and ask suppliers to wait on anything not urgent.');
  elsif coalesce((c->>'cash_balance')::numeric, 1) = 0 and coalesce((c->>'monthly_burn')::numeric, 0) > 0 then
    v_todo := v_todo || jsonb_build_object('p', 1, 'link', '/dashboard/analytics/forecast',
      'text', 'There is no cash in the bank and about ' || analytics.letter_money((c->>'monthly_burn')::numeric, v_cur)
        || ' goes out each month. Look at the cash forecast before the next bill falls due.');
  elsif coalesce((c->>'cash_runway_months')::numeric, 99) > 0 and (c->>'cash_runway_months')::numeric <= 3
        and coalesce((c->>'monthly_burn')::numeric, 0) > 0 then
    v_todo := v_todo || jsonb_build_object('p', 2, 'link', '/dashboard/analytics/forecast',
      'text', 'At the current spending your cash lasts about ' || round((c->>'cash_runway_months')::numeric, 1)
        || ' months. Look at the cash forecast and decide what can wait.');
  end if;

  v_n := 0;
  for v_over in
    select i.customer_name, sum(greatest(i.base_amount - i.base_settled, 0)) as owed, max(current_date - i.due_date) as days_late
      from accounting.invoices i
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial') and i.due_date < current_date
       and i.base_amount - i.base_settled > 0
     group by i.customer_name order by 2 desc limit 3
  loop
    v_n := v_n + 1;
    v_todo := v_todo || jsonb_build_object('p', 3 + v_n, 'link', '/dashboard/accounting/invoices',
      'text', 'Chase ' || coalesce(nullif(v_over.customer_name, ''), 'a customer') || ': '
        || analytics.letter_money(v_over.owed, v_cur) || ' is overdue, the oldest invoice by ' || v_over.days_late || ' days.');
  end loop;

  if coalesce((c->>'ap_overdue')::numeric, 0) > 0 then
    v_todo := v_todo || jsonb_build_object('p', 7, 'link', '/dashboard/accounting/bills',
      'text', 'You are late paying suppliers ' || analytics.letter_money((c->>'ap_overdue')::numeric, v_cur)
        || '. Pay, or agree a new date with them before they ask.');
  end if;
  if coalesce((c->>'revenue_30d')::numeric, 0) > 0 and coalesce((c->>'net_profit_30d')::numeric, 0) < 0 then
    v_todo := v_todo || jsonb_build_object('p', 8, 'link', '/dashboard/analytics/ceo',
      'text', 'Costs are ahead of sales over the last 30 days (profit ' || analytics.letter_money((c->>'net_profit_30d')::numeric, v_cur)
        || '). Open the biggest cost lines and pick one to cut or reprice.');
  end if;
  if coalesce((c->>'top_customer_share_pct')::numeric, 0) >= 50 then
    v_todo := v_todo || jsonb_build_object('p', 9, 'link', '/dashboard/crm',
      'text', 'One customer is ' || round((c->>'top_customer_share_pct')::numeric) || '% of your sales. Start one conversation this week with a customer who could replace part of that.');
  end if;
  if p is not null and coalesce((c->>'dso_days')::numeric, 0) >= 45 and (c->>'dso_days')::numeric > coalesce((p->>'dso_days')::numeric, 0) then
    v_todo := v_todo || jsonb_build_object('p', 10, 'link', '/dashboard/accounting/invoices',
      'text', 'Customers now take ' || round((c->>'dso_days')::numeric) || ' days to pay, up from ' || round((p->>'dso_days')::numeric)
        || '. Send reminders a few days before the due date.');
  end if;

  -- Cash weather (5430), when it is there and can be read
  if to_regprocedure('analytics.cash_weather(uuid)') is not null then
    begin
      execute 'select analytics.cash_weather($1)' into v_cw using p_tenant;
      if v_cw is not null and coalesce((v_cw->'base'->>'low')::numeric, 0) < coalesce((v_cw->>'line')::numeric, 0)
         and (v_cw->'base'->>'low_on') is not null then
        v_todo := v_todo || jsonb_build_object('p', 2, 'link', '/dashboard/analytics/forecast#cash-weather',
          'text', 'The 13-week forecast has cash at its lowest on ' || to_char((v_cw->'base'->>'low_on')::date, 'FMDD Mon')
            || ' (' || analytics.letter_money((v_cw->'base'->>'low')::numeric, v_cur) || ')'
            || coalesce('. Best fix: ' || (v_cw->'moves'->0->>'title'), '') || '.');
      end if;
    exception when others then null;  -- no forecast data or no access: the letter goes out without it
    end;
  end if;

  -- Decision diary (5500): decisions waiting for a look back
  if to_regclass('analytics.decision_diary') is not null then
    begin
      execute 'select count(*) from analytics.decision_diary where tenant_id = $1 and status = ''due''' into v_due using p_tenant;
      if v_due > 0 then
        v_todo := v_todo || jsonb_build_object('p', 11, 'link', '/dashboard/analytics/ceo#diary',
          'text', v_due || case when v_due = 1 then ' decision is' else ' decisions are' end
            || ' waiting for you to look back and write what you learned.');
      end if;
    exception when others then null;
    end;
  end if;

  select coalesce(jsonb_agg(z.j - 'p' order by (z.j->>'p')::int), '[]'::jsonb) into v_todo
    from (select e.j from jsonb_array_elements(v_todo) as e(j) order by (e.j->>'p')::int limit 3) z;
  if jsonb_array_length(v_todo) = 0 then
    v_todo := jsonb_build_array(jsonb_build_object('link', '/dashboard/analytics/ceo',
      'text', 'Nothing urgent this week. Keep the invoices going out on time.'));
  end if;

  v_headline := case
    when coalesce((c->>'cash_balance')::numeric, 0) < 0 then 'Cash is below zero'
    when coalesce((c->>'net_profit_30d')::numeric, 0) < 0 then 'Costs are ahead of sales'
    when p is not null and (c->>'net_profit_30d')::numeric > coalesce((p->>'net_profit_30d')::numeric, 0)
         and coalesce((c->>'revenue_30d')::numeric, 0) >= coalesce((p->>'revenue_30d')::numeric, 0) then 'Sales and profit are up'
    else 'A steady week' end;

  v_body := 'Hello,' || E'\n\n' || 'Here is your week at ' || coalesce(v_name, 'your company') || '. '
    || 'The numbers are from ' || to_char(cur.snapshot_date, 'FMDD Mon YYYY')
    || case when v_stale then ' and are out of date, so check that the daily numbers are still being updated' else '' end || '.'
    || E'\n\nThe three numbers that matter';
  for v_x in select e.j from jsonb_array_elements(v_numbers) as e(j) loop
    v_body := v_body || E'\n- ' || (v_x->>'label') || ': ' || (v_x->>'text') || ' (' || (v_x->>'vs') || ')';
  end loop;
  v_body := v_body || E'\n\nWhat changed since last week';
  if jsonb_array_length(v_changes) = 0 then
    v_body := v_body || E'\n- ' || case when p is null then 'There is no snapshot from a week ago yet, so nothing to compare.' else 'Nothing moved by much.' end;
  else
    for v_x in select e.j from jsonb_array_elements(v_changes) as e(j) loop v_body := v_body || E'\n- ' || (v_x->>'text'); end loop;
  end if;
  v_body := v_body || E'\n\nWhat to do this week';
  for v_x in select e.j from jsonb_array_elements(v_todo) as e(j) loop v_body := v_body || E'\n- ' || (v_x->>'text'); end loop;
  v_body := v_body || E'\n\nThis letter is worked out from your own books by fixed rules. Open the CEO view for the detail behind each line.';

  return jsonb_build_object('as_of', cur.snapshot_date, 'headline', v_headline,
    'subject', 'Your week at ' || coalesce(v_name, 'your company') || ': ' || lower(left(v_headline, 1)) || substr(v_headline, 2),
    'body', v_body,
    'sections', jsonb_build_object('currency', v_cur, 'stale', v_stale, 'company', v_name,
      'numbers', v_numbers, 'changes', v_changes, 'todo', v_todo));
end $$;

-- Write (or, for the owner's button, rewrite) this Monday's letter. Returns the letter id, null when there are no numbers yet.
create or replace function analytics.letter_write(p_tenant uuid, p_replace boolean)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare b jsonb; v_week date := date_trunc('week', current_date)::date; v_id uuid;
begin
  b := analytics.letter_build(p_tenant);
  if b is null then return null; end if;
  insert into analytics.weekly_letters (tenant_id, week_start, as_of, headline, subject, body, sections)
  values (p_tenant, v_week, (b->>'as_of')::date, b->>'headline', b->>'subject', b->>'body', b->'sections')
  on conflict (tenant_id, week_start) do update set
    as_of = excluded.as_of, headline = excluded.headline, subject = excluded.subject, body = excluded.body,
    sections = excluded.sections, created_at = now()
    where p_replace
  returning id into v_id;
  return v_id;  -- null when the cron found this week's letter already written
end $$;

create or replace function analytics.letter_view(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return jsonb_build_object(
    'week_start', date_trunc('week', current_date)::date,
    'letters', coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'week_start', l.week_start, 'as_of', l.as_of,
        'headline', l.headline, 'subject', l.subject, 'body', l.body, 'sections', l.sections, 'created_at', l.created_at)
        order by l.week_start desc)
      from (select * from analytics.weekly_letters w where w.tenant_id = p_tenant order by w.week_start desc limit 26) l), '[]'::jsonb));
end $$;

-- "Write this week's letter now": same letter, rebuilt from today's numbers. Owner, admin or accountant.
create or replace function analytics.letter_generate(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if analytics.letter_write(p_tenant, true) is null then
    raise exception 'There are no daily numbers for this company yet, so there is nothing to write about' using errcode = '22023';
  end if;
  return analytics.letter_view(p_tenant);
end $$;

-- Monday: one letter per company that has an owner and recent daily numbers. Built as the owner (the same checks as
-- the screen apply), kept, and the owners get a notification pointing at it.
create or replace function analytics.letter_write_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; v_id uuid; l analytics.weekly_letters; n int := 0;
begin
  for t in
    select distinct on (m.tenant_id) m.tenant_id, m.user_id
      from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from intelligence.company_snapshots s
                    where s.company_id = m.tenant_id and s.snapshot_date >= current_date - 21)
     order by m.tenant_id, m.user_id
  loop
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', t.user_id, 'role', 'authenticated', 'aal', 'aal2')::text, true);
      perform set_config('request.jwt.claim.sub', t.user_id::text, true);
      v_id := analytics.letter_write(t.tenant_id, false);
      continue when v_id is null;
      select * into l from analytics.weekly_letters where id = v_id;
      insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
      select t.tenant_id, m.user_id, 'Your weekly letter: ' || l.headline,
             left((select string_agg((e->>'label') || ' ' || (e->>'text'), ' · ') from jsonb_array_elements(l.sections->'numbers') e)
                  || E'\nOpen it for what changed and what to do this week.', 1000),
             '/dashboard/analytics/ceo#letter', 'letter:' || l.week_start, 'insights'
        from public.tenant_members m where m.tenant_id = t.tenant_id and m.role = 'owner'
      on conflict do nothing;
      n := n + 1;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  return n;
end $$;

revoke all on function analytics.letter_money(numeric, text), analytics.letter_build(uuid), analytics.letter_write(uuid, boolean),
  analytics.letter_write_all() from public, anon, authenticated;
revoke all on function analytics.letter_view(uuid), analytics.letter_generate(uuid) from public, anon;
grant execute on function analytics.letter_view(uuid), analytics.letter_generate(uuid) to authenticated;

select cron.schedule('weekly-letter-monday', '30 6 * * 1', 'select analytics.letter_write_all()')
 where not exists (select 1 from cron.job where jobname = 'weekly-letter-monday');
