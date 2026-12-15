-- 6830 Bank reconciliation lag.
--
-- Banking (bank_lines, statement import) and Bank feeds (feed_transactions, 982/5311) both hold bank lines that nobody has
-- matched yet. The close checklist (1644) only counts unmatched lines at period end, and self-closing books (5470) only says
-- "reconcile" is a person's job. Neither says how OLD the waiting lines are or how much money sits in them. This does:
-- per bank account, lines still waiting older than 7, 30 and 60 days, with the money in and out involved.
--
-- Waiting means:
--   accounting.bank_lines        status = 'unmatched'   (matched and ignored lines are done)
--   accounting.feed_transactions status = 'review' and bank_line_id is null (a feed line already copied to a bank line is
--                                counted once, through the bank line)
-- Age = today - line date. Lines 7 days old or newer are normal and left out. Buckets: 8-30, 31-60, over 60 days.
-- Rules only, no AI. Read only: no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.

-- Every waiting line older than 7 days, from both sources
create or replace function accounting.rl6830_lines(p_tenant uuid, p_today date)
returns table (account_id uuid, source text, line_date date, amount numeric, age int)
language sql stable security definer set search_path to '' as $$
  select b.account_id, 'statement', b.line_date, b.amount, (p_today - b.line_date)
    from accounting.bank_lines b
   where b.tenant_id = p_tenant and b.status = 'unmatched' and b.line_date < p_today - 7
  union all
  select f.account_id, 'feed', f.txn_date, f.amount, (p_today - f.txn_date)
    from accounting.feed_transactions f
   where f.tenant_id = p_tenant and f.status = 'review' and f.bank_line_id is null and f.txn_date < p_today - 7
$$;

-- The whole answer for one company. No role check: callers are rl6830_rec_lag (checks) and the daily job.
create or replace function accounting.rl6830_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_acc jsonb; v_tot jsonb; v_cur text; v_sentence text;
begin
  with l as (select * from accounting.rl6830_lines(p_tenant, p_today)),
  per as (
    select l.account_id,
      count(*) n, sum(abs(l.amount)) money,
      count(*) filter (where l.age between 8 and 30) n_7, coalesce(sum(abs(l.amount)) filter (where l.age between 8 and 30), 0) m_7,
      count(*) filter (where l.age between 31 and 60) n_30, coalesce(sum(abs(l.amount)) filter (where l.age between 31 and 60), 0) m_30,
      count(*) filter (where l.age > 60) n_60, coalesce(sum(abs(l.amount)) filter (where l.age > 60), 0) m_60,
      coalesce(sum(l.amount) filter (where l.amount > 0), 0) money_in, coalesce(-sum(l.amount) filter (where l.amount < 0), 0) money_out,
      min(l.line_date) oldest, max(l.age) max_age
    from l group by l.account_id)
  select coalesce(jsonb_agg(jsonb_build_object(
      'account_id', p.account_id, 'code', a.code, 'name', a.name,
      'lines', p.n, 'money', round(p.money, 2), 'money_in', round(p.money_in, 2), 'money_out', round(p.money_out, 2),
      'over_7', jsonb_build_object('lines', p.n_7, 'money', round(p.m_7, 2)),
      'over_30', jsonb_build_object('lines', p.n_30, 'money', round(p.m_30, 2)),
      'over_60', jsonb_build_object('lines', p.n_60, 'money', round(p.m_60, 2)),
      'oldest', p.oldest, 'oldest_days', p.max_age,
      'last_reconciled', (select max(r.statement_date) from accounting.reconciliations r
                           where r.tenant_id = p_tenant and r.account_id = p.account_id))
      order by p.max_age desc, p.money desc), '[]'::jsonb),
    jsonb_build_object('lines', coalesce(sum(p.n), 0), 'money', round(coalesce(sum(p.money), 0), 2),
      'over_7', jsonb_build_object('lines', coalesce(sum(p.n_7), 0), 'money', round(coalesce(sum(p.m_7), 0), 2)),
      'over_30', jsonb_build_object('lines', coalesce(sum(p.n_30), 0), 'money', round(coalesce(sum(p.m_30), 0), 2)),
      'over_60', jsonb_build_object('lines', coalesce(sum(p.n_60), 0), 'money', round(coalesce(sum(p.m_60), 0), 2)),
      'accounts', count(*), 'oldest_days', max(p.max_age))
    into v_acc, v_tot
    from per p join accounting.accounts a on a.id = p.account_id and a.tenant_id = p_tenant;

  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_sentence := case
    when (v_tot->>'lines')::int = 0 then 'Every bank line older than a week is matched.'
    else format('%s bank line%s worth %s %s %s waiting more than a week to be matched across %s account%s%s.',
      v_tot->>'lines', case when (v_tot->>'lines')::int = 1 then '' else 's' end, v_cur,
      to_char((v_tot->>'money')::numeric, 'FM999,999,999,990'), case when (v_tot->>'lines')::int = 1 then 'is' else 'are' end,
      v_tot->>'accounts', case when (v_tot->>'accounts')::int = 1 then '' else 's' end,
      case when (v_tot#>>'{over_60,lines}')::int > 0
        then format('; %s of them over 60 days old (%s %s)', v_tot#>>'{over_60,lines}', v_cur, to_char((v_tot#>>'{over_60,money}')::numeric, 'FM999,999,999,990'))
        else '' end)
    end;

  return jsonb_build_object('currency', v_cur, 'today', p_today, 'accounts', v_acc, 'total', v_tot, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function accounting.rl6830_rec_lag(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return accounting.rl6830_build(p_tenant, current_date);
end $$;

-- Daily: tell owners once a month when lines have waited more than 30 days, and once more when any pass 60 days.
create or replace function accounting.rl6830_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM'); v_level text;
begin
  for t in
    select distinct x.tenant_id from (
      select b.tenant_id from accounting.bank_lines b where b.status = 'unmatched' and b.line_date < current_date - 30
      union
      select f.tenant_id from accounting.feed_transactions f where f.status = 'review' and f.bank_line_id is null and f.txn_date < current_date - 30) x
     where exists (select 1 from public.tenant_members o where o.tenant_id = x.tenant_id and o.role = 'owner')
  loop
    begin
      g := accounting.rl6830_build(t.tenant_id, current_date);
      v_level := case when (g#>>'{total,over_60,lines}')::int > 0 then '60'
                      when (g#>>'{total,over_30,lines}')::int > 0 then '30' end;
      continue when v_level is null;
      insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
      select t.tenant_id, o.user_id,
             case v_level when '60' then 'Bank lines unmatched for over 60 days' else 'Bank lines unmatched for over 30 days' end,
             g->>'sentence', '/dashboard/accounting/banking#rec-lag', 'reclag:' || v_level || ':' || v_key, 'insights'
        from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
      on conflict do nothing;
      n := n + 1;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function accounting.rl6830_lines(uuid, date), accounting.rl6830_build(uuid, date),
  accounting.rl6830_notify_all() from public, anon, authenticated;
revoke all on function accounting.rl6830_rec_lag(uuid) from public, anon;
grant execute on function accounting.rl6830_rec_lag(uuid) to authenticated;

select cron.schedule('rec-lag-daily', '39 12 * * *', 'select accounting.rl6830_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'rec-lag-daily');
