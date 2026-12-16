-- 8051 Plain-English report builder: type a question such as "spend on rent by month last year" and get the figures.
--
-- No AI. A fixed word list reads the question and every reading is listed in "why", so the owner sees exactly how
-- the words were understood and can reword if it guessed wrong:
--   what      sales/revenue/turnover/income, expenses/costs/spend, profit, cash/bank,
--             owed to us/receivables/debtors, we owe/payables/creditors/suppliers   (default: sales)
--   narrow    "on <word>" or "for <word>" keeps accounts whose name has that word (e.g. "spend on rent")
--   split     by month / monthly, by account / breakdown, by cost centre / department / branch   (default: one total)
--   when      this month, last month, this quarter, last quarter, this year / year to date, last year,
--             last N months, or a year such as 2025   (default: this year to date)
--   top N     keeps the N biggest rows when split by account or cost centre
-- Reuses accounting.fr_amount (8050) so the account rules match the report templates. Saved questions are per
-- company; anyone in the company can read them, the person who saved one (or a manager) can delete it.

create table if not exists accounting.fr_saved_questions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  title text not null check (length(trim(title)) between 1 and 120),
  question text not null check (length(trim(question)) between 3 and 300),
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists fr_saved_questions_tenant on accounting.fr_saved_questions (tenant_id, created_at desc);
alter table accounting.fr_saved_questions enable row level security;
drop policy if exists tenant_rows on accounting.fr_saved_questions;
create policy tenant_rows on accounting.fr_saved_questions for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = (select auth.uid())));
revoke all on accounting.fr_saved_questions from anon, public;
grant select on accounting.fr_saved_questions to authenticated;

-- Read a question into a spec plus the list of readings. Pure: no data touched.
create or replace function accounting.fr_parse_question(p_question text, p_today date default current_date)
returns jsonb language plpgsql stable set search_path to '' as $$
declare
  q text := ' ' || lower(regexp_replace(coalesce(p_question, ''), '[^a-zA-Z0-9 ]', ' ', 'g')) || ' ';
  why text[] := '{}';
  line jsonb; measure text; grp text := 'total'; v_from date; v_to date := p_today; m text[]; word text; top int;
  m_last text[] := regexp_match(q, '\mlast (\d{1,2}) months\M');
  m_year text[] := regexp_match(q, '\m(19\d\d|20\d\d)\M');
  m_top text[] := regexp_match(q, '\mtop (\d{1,3})\M');
begin
  if length(trim(q)) < 3 then raise exception 'Type a question, for example: sales by month this year'; end if;

  if q ~ '\m(owed to us|owe us|receivable|receivables|debtors)\M' then
    measure := 'Owed by customers';
    line := '{"types":["asset"],"side":"debit","kind":"balance","match":["receivable","debtor"]}';
    why := why || 'Read "owed to us / receivables" as: what customers owe at the end date (asset accounts named receivable or debtor).';
  elsif q ~ '\m(we owe|payable|payables|creditors|suppliers)\M' then
    measure := 'Owed to suppliers';
    line := '{"types":["liability"],"side":"credit","kind":"balance","match":["payable","creditor"]}';
    why := why || 'Read "we owe / payables" as: what you owe at the end date (liability accounts named payable or creditor).';
  elsif q ~ '\m(cash|bank|banks)\M' then
    measure := 'Cash and bank';
    line := '{"types":["asset"],"side":"debit","kind":"balance","match":["cash","bank"]}';
    why := why || 'Read "cash / bank" as: the balance at the end date of asset accounts named cash or bank.';
  elsif q ~ '\m(profit|profits|earnings|earned|margin|net)\M' then
    measure := 'Profit';
    line := '{"types":["revenue","expense"],"side":"credit"}';
    why := why || 'Read "profit" as: income less expenses over the period.';
  elsif q ~ '\m(expense|expenses|cost|costs|spend|spent|spending|paid)\M' then
    measure := 'Spending';
    line := '{"types":["expense"],"side":"debit"}';
    why := why || 'Read "spend / costs" as: expense accounts over the period.';
  else
    measure := 'Sales';
    line := '{"types":["revenue"],"side":"credit"}';
    why := why || case when q ~ '\m(sales|sold|revenue|turnover|income|sell)\M'
                       then 'Read "sales / revenue" as: income accounts over the period.'
                       else 'No measure word found, so showing sales (income accounts). Try words like spend, profit or cash.' end;
  end if;

  m := regexp_match(q, '\m(?:on|for)\s+([a-z]{3,30})\M');
  if m is not null and m[1] not in ('the', 'this', 'last', 'each', 'every', 'month', 'months', 'year', 'years', 'quarter',
                                    'all', 'our', 'my', 'account', 'accounts', 'cost', 'costs', 'department', 'branch') then
    word := m[1];
    line := line || jsonb_build_object('and_match', jsonb_build_array(word));
    why := why || format('Kept only accounts whose name has "%s".', word);
  end if;

  if q ~ '\m(by month|monthly|each month|per month|month by month|trend)\M' then
    grp := 'month'; why := why || 'Split by month.';
  elsif q ~ '\m(by cost cent(re|er)s?|cost cent(re|er)|department|departments|branch|branches|by site)\M' then
    grp := 'cost_center'; why := why || 'Split by cost centre.';
  elsif q ~ '\m(by account|accounts|breakdown|break down|split|each account|detail)\M' then
    grp := 'account'; why := why || 'Split by account.';
  else
    why := why || 'One total (add "by month", "by account" or "by cost centre" to split it).';
  end if;

  if m_last is not null then
    v_from := (p_today - make_interval(months => least(greatest(m_last[1]::int, 1), 60)))::date + 1;
    why := why || format('Period: the last %s months.', m_last[1]);
  elsif q ~ '\mlast month\M' then
    v_from := (date_trunc('month', p_today) - interval '1 month')::date; v_to := (date_trunc('month', p_today) - interval '1 day')::date;
    why := why || 'Period: last calendar month.';
  elsif q ~ '\mthis month\M' then
    v_from := date_trunc('month', p_today)::date; why := why || 'Period: this month so far.';
  elsif q ~ '\mlast quarter\M' then
    v_from := (date_trunc('quarter', p_today) - interval '3 months')::date; v_to := (date_trunc('quarter', p_today) - interval '1 day')::date;
    why := why || 'Period: last calendar quarter.';
  elsif q ~ '\mthis quarter\M' then
    v_from := date_trunc('quarter', p_today)::date; why := why || 'Period: this quarter so far.';
  elsif q ~ '\mlast year\M' then
    v_from := (date_trunc('year', p_today) - interval '1 year')::date; v_to := (date_trunc('year', p_today) - interval '1 day')::date;
    why := why || 'Period: last calendar year.';
  elsif m_year is not null then
    v_from := make_date(m_year[1]::int, 1, 1); v_to := make_date(m_year[1]::int, 12, 31);
    why := why || format('Period: the calendar year %s.', m_year[1]);
  else
    v_from := date_trunc('year', p_today)::date;
    why := why || case when q ~ '\m(this year|year to date|ytd)\M' then 'Period: this year so far.'
                       else 'No period found, so using this year so far.' end;
  end if;

  if m_top is not null then
    top := least(greatest(m_top[1]::int, 1), 100);
    why := why || format('Keeping the top %s rows.', top);
  end if;

  if coalesce(line->>'kind', 'flow') = 'balance' then
    why := why || 'A balance is a point in time, so it shows the position at the end date (or at each month end).';
  end if;

  return jsonb_build_object('measure', measure, 'line', line, 'group', grp, 'from', v_from, 'to', v_to,
                            'top', top, 'filter_word', word, 'why', to_jsonb(why));
end $$;

-- Answer a question with figures.
create or replace function accounting.fr_ask(p_tenant uuid, p_question text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  s jsonb; ln jsonb; v_from date; v_to date; grp text; top int; bal boolean; v_rows jsonb;
begin
  perform accounting.require_member(p_tenant);
  s := accounting.fr_parse_question(p_question);
  ln := s->'line'; v_from := (s->>'from')::date; v_to := (s->>'to')::date; grp := s->>'group';
  top := (s->>'top')::int; bal := coalesce(ln->>'kind', 'flow') = 'balance';

  if grp = 'month' then
    select jsonb_agg(jsonb_build_object('label', to_char(mo, 'Mon YYYY'),
             'amount', accounting.fr_amount(p_tenant, ln, greatest(mo, v_from), least((mo + interval '1 month - 1 day')::date, v_to)))
             order by mo)
      into v_rows
      from generate_series(date_trunc('month', v_from)::date, v_to, interval '1 month') g(mo0),
           lateral (select g.mo0::date mo) x;
  elsif grp in ('account', 'cost_center') then
    with base as (
      select case when grp = 'account' then a.code || ' ' || a.name else coalesce(cc.code || ' ' || cc.name, 'No cost centre') end lbl,
             case when ln->>'side' = 'credit' then l.credit - l.debit else l.debit - l.credit end amt
        from accounting.journal_lines l
        join accounting.journal_entries e on e.id = l.entry_id
        join accounting.accounts a on a.id = l.account_id
        left join accounting.cost_centers cc on cc.id = l.cost_center_id and cc.tenant_id = p_tenant
       where l.tenant_id = p_tenant
         and a.type in (select jsonb_array_elements_text(ln->'types'))
         and (ln->'match' is null or exists (select 1 from jsonb_array_elements_text(ln->'match') w where a.name ilike '%' || w || '%'))
         and (ln->'and_match' is null or exists (select 1 from jsonb_array_elements_text(ln->'and_match') w where a.name ilike '%' || w || '%'))
         and e.entry_date <= v_to
         and (bal or (e.entry_date >= v_from and coalesce(e.source_type, '') <> 'closing'))),
    g as (select lbl, round(sum(amt), 2) amount from base group by lbl having round(sum(amt), 2) <> 0),
    r as (select g.*, row_number() over (order by abs(amount) desc, lbl) rn from g)
    select jsonb_agg(jsonb_build_object('label', lbl, 'amount', amount) order by abs(amount) desc, lbl)
      into v_rows from r where rn <= coalesce(top, 500);
  else
    v_rows := jsonb_build_array(jsonb_build_object('label', s->>'measure', 'amount', accounting.fr_amount(p_tenant, ln, v_from, v_to)));
  end if;

  v_rows := coalesce(v_rows, '[]'::jsonb);
  return s - 'line' || jsonb_build_object(
    'question', trim(p_question), 'currency', accounting.base_currency(p_tenant), 'balance', bal, 'rows', v_rows,
    'total', case when bal and grp = 'month' then null
                  else (select coalesce(sum((r->>'amount')::numeric), 0) from jsonb_array_elements(v_rows) r) end);
end $$;

create or replace function accounting.fr_list_questions(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform accounting.require_member(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'title', title, 'question', question, 'created_at', created_at,
                     'mine', created_by = (select auth.uid())) order by created_at desc)
                     from accounting.fr_saved_questions where tenant_id = p_tenant), '[]'::jsonb);
end $$;

create or replace function accounting.fr_save_question(p_tenant uuid, p_title text, p_question text)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform accounting.require_member(p_tenant);
  if length(trim(coalesce(p_title, ''))) not between 1 and 120 then raise exception 'Give the report a name of up to 120 characters'; end if;
  if length(trim(coalesce(p_question, ''))) not between 3 and 300 then raise exception 'The question must be 3 to 300 characters'; end if;
  if (select count(*) from accounting.fr_saved_questions where tenant_id = p_tenant) >= 200 then
    raise exception 'You have 200 saved reports. Delete some before saving more';
  end if;
  insert into accounting.fr_saved_questions (tenant_id, title, question, created_by)
  values (p_tenant, trim(p_title), trim(p_question), (select auth.uid())) returning id into v_id;
  return v_id;
end $$;

create or replace function accounting.fr_delete_question(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare v_owner uuid;
begin
  perform accounting.require_member(p_tenant);
  select created_by into v_owner from accounting.fr_saved_questions where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'That saved report no longer exists'; end if;
  if v_owner is distinct from (select auth.uid()) then
    perform accounting.require_manager(p_tenant);
  end if;
  delete from accounting.fr_saved_questions where id = p_id and tenant_id = p_tenant;
end $$;

revoke all on function accounting.fr_parse_question(text, date) from public, anon;
revoke all on function accounting.fr_ask(uuid, text) from public, anon;
revoke all on function accounting.fr_list_questions(uuid) from public, anon;
revoke all on function accounting.fr_save_question(uuid, text, text) from public, anon;
revoke all on function accounting.fr_delete_question(uuid, uuid) from public, anon;
grant execute on function accounting.fr_parse_question(text, date) to authenticated;
grant execute on function accounting.fr_ask(uuid, text) to authenticated;
grant execute on function accounting.fr_list_questions(uuid) to authenticated;
grant execute on function accounting.fr_save_question(uuid, text, text) to authenticated;
grant execute on function accounting.fr_delete_question(uuid, uuid) to authenticated;
