-- 1678: four Brain agents for banking and cash. Rules only, no AI.
--
--   bank_post_unmatched   Unmatched bank statement lines (not ones the 'banking' agent would match to an existing
--                         ledger entry) that either match an active bank rule (same test as accounting.bank_rule_matches)
--                         or have a recurring payee history: the same payee text, same direction and an amount within
--                         10% posted 2 or more times before from the same bank account, always to one and the same
--                         account. Lines with neither are never proposed. Approving re-checks each line and posts it
--                         through accounting.post_bank_line (a balanced two-line entry, the line becomes matched).
--   bank_rule_suggest     3 or more bank lines posted by hand (journal source 'bank') with the same payee text and
--                         direction, from one bank account, all to the same account, that no active bank rule covers.
--                         Approving re-checks and saves the rule through accounting.save_bank_rule.
--   idle_cash (owner)     Cash in cash/bank accounts above the minimum cash (treasury.settings.min_cash) plus the
--                         outflows of the next 90 days in the 13-week forecast (accounting.cash_forecast_13w_detail,
--                         1646). Only runs when a minimum cash is set. Smallest surplus worth proposing: the agent's
--                         spend limit, else 1,000. Approving adds a to-do with the figures. It never moves money and
--                         never creates a deposit transaction (accounting.request_deposit_txn posts at once under the
--                         approval limit, so it is not a draft and is not used).
--                         Note: the older 'cash' agent (planning.propose_cash, Finance command centre) records a
--                         decision for an amount the screen passes in; this agent works the amount out by rules.
--   fx_exposure (owner)   Per foreign currency: open receivables and payables from accounting.fx_revaluation_preview
--                         (existing), plus foreign bank balances (latest accounting.cash_foreign_balances per account,
--                         same formula as accounting.fx_bank_revaluation_preview), the latest exchange rate, the net
--                         exposure in home currency and the revaluation change at that rate. Proposed when the net
--                         exposure is at or above the agent's spend limit, else 10,000 home currency. Approving adds a
--                         to-do per currency. No trades, no hedging advice beyond "consider".
--
-- Each agent is a row in planning.agent_registry: planning.run_agent calls planning.scan_<key>, and
-- planning.decide_agent (1655) calls planning.approve_<key>(p_tenant, p_proposal) after marking the proposal approved.
-- Needs 1646 (idle_cash; without it the agent proposes nothing and says so) and 1655. Money sits in "amount"/"total".
-- Additive only. Undo: supabase/rollback/1678_banking_cash_agents_down.sql

-- ---------------------------------------------------------------------------------------------------------------
-- shared
-- ---------------------------------------------------------------------------------------------------------------
-- Payee text of a bank line: lower case, cut at the first digit, trailing month names and punctuation removed.
-- Always a prefix of lower(description), so it works as a bank rule's match text.
create or replace function planning.bank_payee_key(p_text text)
returns text
language sql
immutable
set search_path to ''
as $function$
  select nullif(btrim(regexp_replace(
           regexp_replace(lower(btrim(coalesce(p_text, ''))), '[0-9].*$', ''),
           '([^a-z]|\m(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec|january|february|march|april|june|july|august|september|october|november|december)\M)+$',
           '')), '');
$function$;

revoke all on function planning.bank_payee_key(text) from public, anon, authenticated;

-- Load a proposal for an approve_ function: only while decide_agent has it marked approved
create or replace function planning.bankcash_proposal(p_tenant uuid, p_proposal uuid, p_agent text, p_owner_only boolean)
returns planning.agent_proposals
language plpgsql
stable
set search_path to ''
as $function$
declare
  p planning.agent_proposals;
  v_role text;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  v_role := accounting.require_manager(p_tenant);
  if p_owner_only and v_role <> 'owner' then
    raise exception 'Only an owner can approve what this agent prepared' using errcode = '42501';
  end if;
  select * into p from planning.agent_proposals x where x.id = p_proposal and x.tenant_id = p_tenant and x.agent = p_agent;
  if not found then raise exception 'Proposal not found'; end if;
  if p.status <> 'approved' then raise exception 'Approve this from the agent''s proposal first'; end if;
  return p;
end;
$function$;

revoke all on function planning.bankcash_proposal(uuid, uuid, text, boolean) from public, anon, authenticated;

-- Hand-posted bank lines: line, bank account, payee text, the account it was posted to
create or replace function planning.bank_posted_history(p_tenant uuid)
returns table(line_id uuid, bank_account_id uuid, payee text, amount numeric, line_date date, account_id uuid)
language sql
stable
set search_path to ''
as $function$
  select b.id, b.account_id, planning.bank_payee_key(b.description), b.amount, b.line_date, l.account_id
  from accounting.bank_lines b
  join accounting.journal_entries e on e.tenant_id = p_tenant and e.source_type = 'bank' and e.source_id = b.id
  join accounting.journal_lines l on l.entry_id = e.id and l.account_id <> b.account_id
  where b.tenant_id = p_tenant and b.status = 'matched'
    and length(coalesce(planning.bank_payee_key(b.description), '')) >= 3;
$function$;

revoke all on function planning.bank_posted_history(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- bank_post_unmatched
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.bank_post_candidates(p_tenant uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with u as (
    select b.* from accounting.bank_lines b
    where b.tenant_id = p_tenant and b.status = 'unmatched' and b.fingerprint not like 'manual:%' and b.amount <> 0
      -- lines the 'banking' agent can match to an existing ledger entry are left to it
      and not exists (
        select 1 from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
        where l.tenant_id = p_tenant and l.account_id = b.account_id and l.debit - l.credit = b.amount
          and abs(e.entry_date - b.line_date) <= 7
          and not exists (select 1 from accounting.bank_lines x where x.journal_line_id = l.id))
  ), hist as (select * from planning.bank_posted_history(p_tenant)
  ), c as (
    select u.id, u.account_id as bank_account_id, u.line_date, u.description, u.amount,
      r.id as rule_id, r.name as rule_name, r.account_id as rule_account, coalesce(nullif(btrim(r.memo), ''), u.description) as rule_memo,
      h.account_id as hist_account, h.n as hist_n
    from u
    left join lateral (
      select r.* from accounting.bank_rules r
      join accounting.accounts a on a.id = r.account_id and a.is_active
      where r.tenant_id = p_tenant and r.is_active
        and (r.bank_account_id is null or r.bank_account_id = u.account_id)
        and strpos(lower(u.description), lower(btrim(r.match_text))) > 0
        and (r.direction = 'any' or (r.direction = 'in' and u.amount > 0) or (r.direction = 'out' and u.amount < 0))
        and (r.min_amount is null or abs(u.amount) >= r.min_amount)
        and (r.max_amount is null or abs(u.amount) <= r.max_amount)
      order by r.position, r.created_at limit 1) r on true
    left join lateral (
      select min(hh.account_id::text)::uuid as account_id, count(*)::int as n
      from hist hh
      where hh.bank_account_id = u.account_id and hh.payee = planning.bank_payee_key(u.description)
        and sign(hh.amount) = sign(u.amount) and abs(hh.amount) between abs(u.amount) * 0.9 and abs(u.amount) * 1.1
      having count(*) >= 2 and count(distinct hh.account_id) = 1) h on true
  ), pick as (
    select c.*, coalesce(c.rule_account, c.hist_account) as account_id,
      case when c.rule_account is not null then 'rule' else 'history' end as source
    from c where c.rule_account is not null or c.hist_account is not null
  )
  select jsonb_build_object(
    'items', coalesce(jsonb_agg(jsonb_build_object(
      'key', 'bankpost:' || p.id, 'bank_line_id', p.id, 'bank_account_id', p.bank_account_id,
      'bank_account', ba.code || ' ' || ba.name, 'date', p.line_date, 'detail', p.description, 'amount', p.amount,
      'account_id', p.account_id, 'account', a.code || ' ' || a.name, 'source', p.source,
      'rule_id', p.rule_id, 'rule_name', p.rule_name, 'history_count', p.hist_n,
      'memo', case when p.source = 'rule' then p.rule_memo else p.description end,
      'title', 'Post ' || p.description || ' to ' || a.code || ' ' || a.name,
      'why', case when p.source = 'rule' then 'Matches the bank rule "' || p.rule_name || '"'
                  else 'Same payee and a similar amount posted ' || p.hist_n || ' times before from this bank account, every time to ' || a.code || ' ' || a.name end,
      'link', '/saas/accounting/banking') order by p.line_date, p.id), '[]'::jsonb),
    'total', coalesce(round(sum(abs(p.amount)), 2), 0))
  from pick p
  join accounting.accounts a on a.id = p.account_id and a.is_active and a.code not in ('1200', '2000')
  join accounting.accounts ba on ba.id = p.bank_account_id;
$function$;

revoke all on function planning.bank_post_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_bank_post_unmatched(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  c jsonb := planning.bank_post_candidates(p_tenant);
  n int;
begin
  items := c->'items'; total := (c->>'total')::numeric; n := jsonb_array_length(items);
  title := case when n = 0 then 'No bank lines to post' when n = 1 then '1 bank line to post' else n || ' bank lines to post' end;
  summary := 'Unmatched bank lines that match one of your bank rules, or whose payee was posted 2 or more times before '
    || 'from the same bank account with a similar amount (within 10%), always to the same account. Lines with no rule '
    || 'and no such history are left for you. Approving posts each line to that account; you can unmatch any from Banking.';
  return next;
end;
$function$;

revoke all on function planning.scan_bank_post_unmatched(uuid) from public, anon, authenticated;

create or replace function planning.approve_bank_post_unmatched(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.bankcash_proposal(p_tenant, p_proposal, 'bank_post_unmatched', false);
  cur jsonb := planning.bank_post_candidates(p_tenant)->'items';
  it jsonb; now_it jsonb;
  v_entry uuid;
  v_done jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select y into now_it from jsonb_array_elements(cur) y
     where y->>'bank_line_id' = it->>'bank_line_id' and y->>'account_id' = it->>'account_id';
    if now_it is null then
      v_skipped := v_skipped || jsonb_build_object('bank_line_id', it->>'bank_line_id', 'detail', it->>'detail',
        'reason', 'already dealt with, or no longer matches a rule or history');
      continue;
    end if;
    v_entry := accounting.post_bank_line(p_tenant, (now_it->>'bank_line_id')::uuid, (now_it->>'account_id')::uuid, now_it->>'memo');
    v_done := v_done || jsonb_build_object('bank_line_id', now_it->>'bank_line_id', 'entry_id', v_entry,
      'detail', now_it->>'detail', 'account', now_it->>'account', 'amount', (now_it->>'amount')::numeric);
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'bank_post_unmatched', 'posted', v_done, 'skipped', v_skipped,
    'total', (select coalesce(sum(abs((d->>'amount')::numeric)), 0) from jsonb_array_elements(v_done) d),
    'message', jsonb_array_length(v_done) || ' bank line' || case when jsonb_array_length(v_done) = 1 then '' else 's' end || ' posted.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end);
end;
$function$;

revoke all on function planning.approve_bank_post_unmatched(uuid, uuid) from public, anon;
grant execute on function planning.approve_bank_post_unmatched(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- bank_rule_suggest
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.bank_rule_candidates(p_tenant uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with h as (
    select x.*, b.description from planning.bank_posted_history(p_tenant) x join accounting.bank_lines b on b.id = x.line_id
  ), g as (
    select h.bank_account_id, h.payee, sign(h.amount) as dir, min(h.account_id::text)::uuid as account_id,
      count(*)::int as n, round(sum(abs(h.amount)), 2) as amount, max(h.line_date) as last_date
    from h
    group by h.bank_account_id, h.payee, sign(h.amount)
    having count(*) >= 3 and count(distinct h.account_id) = 1
  )
  select jsonb_build_object(
    'items', coalesce(jsonb_agg(jsonb_build_object(
      'key', 'bankrule:' || g.bank_account_id || ':' || md5(g.payee || ':' || g.dir),
      'bank_account_id', g.bank_account_id, 'bank_account', ba.code || ' ' || ba.name,
      'match_text', g.payee, 'direction', case when g.dir > 0 then 'in' else 'out' end,
      'name', left(initcap(g.payee), 80), 'account_id', g.account_id, 'account', a.code || ' ' || a.name,
      'count', g.n, 'amount', g.amount, 'last_date', g.last_date,
      'title', 'Bank rule: "' || g.payee || '" to ' || a.code || ' ' || a.name,
      'why', g.n || ' lines with "' || g.payee || '" (money ' || case when g.dir > 0 then 'in' else 'out' end
        || ') were posted by hand to ' || a.code || ' ' || a.name || ' and no bank rule covers them',
      'link', '/saas/accounting/banking') order by g.n desc, g.payee), '[]'::jsonb),
    'total', coalesce(sum(g.amount), 0))
  from g
  join accounting.accounts a on a.id = g.account_id and a.tenant_id = p_tenant and a.is_active and a.code not in ('1200', '2000')
  join accounting.accounts ba on ba.id = g.bank_account_id
  where not exists (
    select 1 from h join accounting.bank_rules r on r.tenant_id = p_tenant and r.is_active
     and (r.bank_account_id is null or r.bank_account_id = h.bank_account_id)
     and strpos(lower(h.description), lower(btrim(r.match_text))) > 0
     and (r.direction = 'any' or (r.direction = 'in' and h.amount > 0) or (r.direction = 'out' and h.amount < 0))
    where h.bank_account_id = g.bank_account_id and h.payee = g.payee and sign(h.amount) = g.dir);
$function$;

revoke all on function planning.bank_rule_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_bank_rule_suggest(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  c jsonb := planning.bank_rule_candidates(p_tenant);
  n int;
begin
  items := c->'items'; total := (c->>'total')::numeric; n := jsonb_array_length(items);
  title := case when n = 0 then 'No bank rules to suggest' when n = 1 then '1 bank rule to add' else n || ' bank rules to add' end;
  summary := 'Payees posted by hand 3 or more times from the same bank account, always to the same account, with no bank '
    || 'rule that covers them. Approving saves each rule (look for the payee text, same direction, any amount); '
    || 'you can edit or switch off any rule in Banking.';
  return next;
end;
$function$;

revoke all on function planning.scan_bank_rule_suggest(uuid) from public, anon, authenticated;

create or replace function planning.approve_bank_rule_suggest(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.bankcash_proposal(p_tenant, p_proposal, 'bank_rule_suggest', false);
  cur jsonb := planning.bank_rule_candidates(p_tenant)->'items';
  it jsonb; now_it jsonb;
  v_rule uuid;
  v_done jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select y into now_it from jsonb_array_elements(cur) y where y->>'key' = it->>'key' and y->>'account_id' = it->>'account_id';
    if now_it is null then
      v_skipped := v_skipped || jsonb_build_object('match_text', it->>'match_text', 'reason', 'a rule already covers it, or the history changed');
      continue;
    end if;
    v_rule := accounting.save_bank_rule(p_tenant, null, now_it->>'name', now_it->>'match_text', now_it->>'direction',
      null, null, (now_it->>'bank_account_id')::uuid, (now_it->>'account_id')::uuid, null, 100, true);
    v_done := v_done || jsonb_build_object('rule_id', v_rule, 'name', now_it->>'name', 'match_text', now_it->>'match_text',
      'direction', now_it->>'direction', 'account', now_it->>'account');
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'bank_rule_suggest', 'rules', v_done, 'skipped', v_skipped,
    'message', jsonb_array_length(v_done) || ' bank rule' || case when jsonb_array_length(v_done) = 1 then '' else 's' end || ' saved.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end);
end;
$function$;

revoke all on function planning.approve_bank_rule_suggest(uuid, uuid) from public, anon;
grant execute on function planning.approve_bank_rule_suggest(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- idle_cash (owner)
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.idle_cash_check(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  fc jsonb;
  v_cur text := accounting.base_currency(p_tenant);
  v_cash numeric; v_min numeric; v_out numeric; v_surplus numeric;
  v_floor numeric := coalesce((planning.agent_setting(p_tenant, 'idle_cash')).spend_limit, 1000);
  v_subj constant text := 'Move spare cash to a deposit or savings account';
  v_note text;
begin
  if to_regprocedure('accounting.cash_forecast_13w_detail(uuid,date)') is null then
    return jsonb_build_object('items', '[]'::jsonb, 'total', 0, 'note', 'The 13-week cash forecast is not installed, so spare cash is not worked out.');
  end if;
  execute 'select accounting.cash_forecast_13w_detail($1, null)' into fc using p_tenant;
  v_cash := round(coalesce((fc->>'opening_cash')::numeric, 0), 2);
  v_min := round(coalesce((fc->>'min_cash')::numeric, 0), 2);
  select round(coalesce(-sum((i->>'amount')::numeric), 0), 2) into v_out
    from jsonb_array_elements(coalesce(fc->'items', '[]'::jsonb)) i
   where (i->>'amount')::numeric < 0 and (i->>'on')::date <= (fc->>'start')::date + 89;
  v_surplus := round(v_cash - v_min - v_out, 2);

  if v_min <= 0 then
    v_note := 'No minimum cash is set, so no spare cash is proposed. Set one in Finance.';
  elsif v_surplus < greatest(v_floor, 0.01) then
    v_note := 'Cash ' || v_cash || ' does not exceed minimum cash ' || v_min || ' plus 90 days of outflows ' || v_out
      || ' by at least ' || v_floor || '.';
  elsif exists (select 1 from crm.activities a where a.tenant_id = p_tenant and a.kind = 'task' and a.done_at is null and a.subject = v_subj) then
    v_note := 'A to-do to move spare cash is already open.';
  end if;

  return jsonb_build_object('cash', v_cash, 'min_cash', v_min, 'outflows_90d', v_out, 'surplus', v_surplus, 'currency', v_cur,
    'floor', v_floor, 'note', v_note, 'task', v_subj,
    'total', case when v_note is null then v_surplus else 0 end,
    'items', case when v_note is not null then '[]'::jsonb else jsonb_build_array(jsonb_build_object(
      'key', 'idle:' || to_char(current_date, 'YYYY-MM-DD'), 'amount', v_surplus, 'currency', v_cur,
      'cash', v_cash, 'min_cash', v_min, 'outflows_90d', v_out, 'task', v_subj,
      'title', 'Move ' || v_surplus || ' ' || v_cur || ' of spare cash to a deposit or savings account',
      'why', 'Cash ' || v_cash || ' less minimum cash ' || v_min || ' less forecast outflows of the next 90 days ' || v_out
        || ' leaves ' || v_surplus || ' not needed in that time',
      'link', '/dashboard/analytics/forecast')) end);
end;
$function$;

revoke all on function planning.idle_cash_check(uuid) from public, anon, authenticated;

create or replace function planning.scan_idle_cash(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  c jsonb := planning.idle_cash_check(p_tenant);
begin
  items := c->'items'; total := (c->>'total')::numeric;
  title := case when jsonb_array_length(items) = 0 then 'No spare cash to move'
                else 'Spare cash: ' || (c->>'surplus') || ' ' || (c->>'currency') end;
  summary := 'Cash in cash and bank accounts ' || (c->>'cash') || ', minimum cash ' || (c->>'min_cash')
    || ', outflows in the next 90 days of the 13-week forecast ' || (c->>'outflows_90d') || '. '
    || coalesce(c->>'note', 'Approving adds a to-do to move the surplus to a deposit or savings account. Get-ly never moves money; you make the transfer yourself.');
  return next;
end;
$function$;

revoke all on function planning.scan_idle_cash(uuid) from public, anon, authenticated;

create or replace function planning.approve_idle_cash(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.bankcash_proposal(p_tenant, p_proposal, 'idle_cash', true);
  c jsonb := planning.idle_cash_check(p_tenant);
  it jsonb;
begin
  select x into it from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) limit 1;
  if it is null then
    return jsonb_build_object('ok', true, 'agent', 'idle_cash', 'tasks', '[]'::jsonb, 'total', 0, 'message', 'Nothing to do.');
  end if;
  if jsonb_array_length(c->'items') = 0 then
    return jsonb_build_object('ok', true, 'agent', 'idle_cash', 'tasks', '[]'::jsonb, 'total', 0,
      'message', 'No to-do added: ' || coalesce(c->>'note', 'there is no spare cash now.'));
  end if;
  insert into crm.activities (tenant_id, kind, subject, body, due_on, owner_id, created_by)
  values (p_tenant, 'task', c->>'task',
    'Spare cash: ' || (c->>'surplus') || ' ' || (c->>'currency') || chr(10)
      || 'Cash in cash and bank accounts: ' || (c->>'cash') || chr(10)
      || 'Minimum cash: ' || (c->>'min_cash') || chr(10)
      || 'Forecast outflows, next 90 days: ' || (c->>'outflows_90d') || chr(10) || chr(10)
      || 'Consider moving up to this amount to a deposit or savings account. Get-ly does not move money; make the transfer with your bank, then record it.'
      || chr(10) || 'Open: /dashboard/analytics/forecast' || chr(10) || 'From the idle_cash agent.',
    current_date + 3, auth.uid(), auth.uid());
  return jsonb_build_object('ok', true, 'agent', 'idle_cash', 'tasks', jsonb_build_array(c->>'task'),
    'amount', (c->>'surplus')::numeric, 'total', (c->>'surplus')::numeric, 'moved', 0,
    'message', 'To-do added to move ' || (c->>'surplus') || ' ' || (c->>'currency') || ' of spare cash. No money was moved.');
end;
$function$;

revoke all on function planning.approve_idle_cash(uuid, uuid) from public, anon;
grant execute on function planning.approve_idle_cash(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- fx_exposure (owner)
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.fx_exposure_check(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  v_home text := accounting.base_currency(p_tenant);
  v_limit numeric := coalesce((planning.agent_setting(p_tenant, 'fx_exposure')).spend_limit, 10000);
  v_items jsonb; v_all jsonb; v_norate jsonb;
begin
  with docs as (
    select r.kind, r.currency, r.foreign_open, r.change from accounting.fx_revaluation_preview(p_tenant, current_date) r
  ), bank as (
    select c.currency, cb.foreign_balance, cb.as_of, a.id as account_id
    from accounting.accounts a
    join accounting.cash_account_currency c on c.account_id = a.id
    join lateral (select x.foreign_balance, x.as_of from accounting.cash_foreign_balances x
                   where x.account_id = a.id and x.tenant_id = p_tenant and x.as_of <= current_date
                   order by x.as_of desc limit 1) cb on true
    where a.tenant_id = p_tenant and a.is_cash and c.currency is not null and c.currency <> v_home
  ), rate as (
    select cur.currency, r.rate, r.rate_date
    from (select currency from docs union select currency from bank) cur
    join lateral (select x.rate, x.rate_date from accounting.exchange_rates x where x.tenant_id = p_tenant and x.currency = cur.currency
                   and x.rate_date <= current_date order by x.rate_date desc limit 1) r on true
  ), bankv as (
    select b.currency, sum(b.foreign_balance) as fb,
      sum(round(b.foreign_balance * r.rate, 2) - (select coalesce(sum(l.debit - l.credit), 0) from accounting.journal_lines l
           join accounting.journal_entries e on e.id = l.entry_id
           where l.tenant_id = p_tenant and l.account_id = b.account_id and e.entry_date <= b.as_of)) as change
    from bank b join rate r on r.currency = b.currency group by b.currency
  ), per as (
    select r.currency, r.rate, r.rate_date,
      coalesce((select sum(d.foreign_open) from docs d where d.currency = r.currency and d.kind = 'receivable'), 0) as ar,
      coalesce((select sum(d.foreign_open) from docs d where d.currency = r.currency and d.kind = 'payable'), 0) as ap,
      coalesce((select bv.fb from bankv bv where bv.currency = r.currency), 0) as bk,
      coalesce((select sum(case when d.kind = 'receivable' then d.change else -d.change end) from docs d where d.currency = r.currency), 0)
        + coalesce((select bv.change from bankv bv where bv.currency = r.currency), 0) as reval
    from rate r
  ), x as (
    select per.*, per.ar - per.ap + per.bk as net, round((per.ar - per.ap + per.bk) * per.rate, 2) as net_home from per
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', 'fx:' || x.currency, 'currency', x.currency, 'receivables', round(x.ar, 2), 'payables', round(x.ap, 2),
      'bank', round(x.bk, 2), 'net', round(x.net, 2), 'rate', x.rate, 'rate_date', x.rate_date,
      'net_home', x.net_home, 'amount', abs(x.net_home), 'revaluation', round(x.reval, 2), 'home_currency', v_home,
      'task', 'Review ' || x.currency || ' currency exposure',
      'title', x.currency || ' exposure ' || round(x.net, 2) || ' (' || x.net_home || ' ' || v_home || ')',
      'why', 'Open receivables ' || round(x.ar, 2) || ', payables ' || round(x.ap, 2) || ', bank ' || round(x.bk, 2) || ' ' || x.currency
        || '. At the latest rate ' || x.rate || ' (' || to_char(x.rate_date, 'FMDD Mon YYYY') || ') the net is ' || x.net_home || ' ' || v_home
        || ' and revaluing would change the books by ' || round(x.reval, 2) || ' ' || v_home,
      'link', '/saas/accounting/fx') order by abs(x.net_home) desc)
      filter (where abs(x.net_home) >= v_limit
        and not exists (select 1 from crm.activities a where a.tenant_id = p_tenant and a.kind = 'task' and a.done_at is null
                          and a.subject = 'Review ' || x.currency || ' currency exposure')), '[]'::jsonb),
    coalesce(jsonb_agg(jsonb_build_object('currency', x.currency, 'net_home', x.net_home)), '[]'::jsonb)
  into v_items, v_all
  from x;

  select coalesce(jsonb_agg(distinct o.currency), '[]'::jsonb) into v_norate
  from (select i.currency from accounting.invoices i where i.tenant_id = p_tenant and i.status in ('sent', 'partial')
          and i.currency is not null and i.currency <> v_home
        union select b.currency from accounting.bills b where b.tenant_id = p_tenant and b.status in ('open', 'partial')
          and b.currency is not null and b.currency <> v_home) o
  where not exists (select 1 from accounting.exchange_rates r where r.tenant_id = p_tenant and r.currency = o.currency and r.rate_date <= current_date);

  return jsonb_build_object('home_currency', v_home, 'threshold', v_limit, 'items', v_items, 'currencies', v_all, 'no_rate', v_norate,
    'total', (select coalesce(sum((i->>'amount')::numeric), 0) from jsonb_array_elements(v_items) i));
end;
$function$;

revoke all on function planning.fx_exposure_check(uuid) from public, anon, authenticated;

create or replace function planning.scan_fx_exposure(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare
  c jsonb := planning.fx_exposure_check(p_tenant);
  n int;
begin
  items := c->'items'; total := (c->>'total')::numeric; n := jsonb_array_length(items);
  title := case when n = 0 then 'No currency exposure above the limit' when n = 1 then '1 currency exposure to review'
                else n || ' currency exposures to review' end;
  summary := 'Open receivables, payables and bank balances in foreign currencies, valued at the latest exchange rate. '
    || 'Shown when the net exposure is ' || (c->>'threshold') || ' ' || (c->>'home_currency') || ' or more. '
    || case when jsonb_array_length(c->'no_rate') > 0 then 'No exchange rate for ' || (select string_agg(v, ', ') from jsonb_array_elements_text(c->'no_rate') v)
         || ', so those are not counted. ' else '' end
    || 'Approving adds a to-do per currency. Get-ly does not trade currencies.';
  return next;
end;
$function$;

revoke all on function planning.scan_fx_exposure(uuid) from public, anon, authenticated;

create or replace function planning.approve_fx_exposure(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.bankcash_proposal(p_tenant, p_proposal, 'fx_exposure', true);
  c jsonb := planning.fx_exposure_check(p_tenant);
  it jsonb; now_it jsonb;
  v_done jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select y into now_it from jsonb_array_elements(c->'items') y where y->>'key' = it->>'key';
    if now_it is null then
      v_skipped := v_skipped || jsonb_build_object('currency', it->>'currency', 'reason', 'below the limit now, or a to-do is already open');
      continue;
    end if;
    insert into crm.activities (tenant_id, kind, subject, body, due_on, owner_id, created_by)
    values (p_tenant, 'task', now_it->>'task',
      now_it->>'currency' || ' exposure at the latest rate ' || (now_it->>'rate') || ' (' || (now_it->>'rate_date') || ')' || chr(10)
        || 'Open receivables: ' || (now_it->>'receivables') || chr(10)
        || 'Open payables: ' || (now_it->>'payables') || chr(10)
        || 'Bank balances: ' || (now_it->>'bank') || chr(10)
        || 'Net: ' || (now_it->>'net') || ' ' || (now_it->>'currency') || ' = ' || (now_it->>'net_home') || ' ' || (now_it->>'home_currency') || chr(10)
        || 'Revaluation change at this rate: ' || (now_it->>'revaluation') || ' ' || (now_it->>'home_currency') || chr(10) || chr(10)
        || 'Consider whether to collect, pay or convert to reduce this exposure, and run the currency revaluation at month end. '
        || 'Get-ly does not trade currencies.' || chr(10) || 'Open: /saas/accounting/fx' || chr(10) || 'From the fx_exposure agent.',
      current_date + 5, auth.uid(), auth.uid());
    v_done := v_done || jsonb_build_object('currency', now_it->>'currency', 'net_home', (now_it->>'net_home')::numeric,
      'revaluation', (now_it->>'revaluation')::numeric, 'amount', (now_it->>'amount')::numeric);
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'fx_exposure', 'tasks', v_done, 'skipped', v_skipped,
    'total', (select coalesce(sum((d->>'amount')::numeric), 0) from jsonb_array_elements(v_done) d),
    'message', jsonb_array_length(v_done) || ' currency exposure to-do' || case when jsonb_array_length(v_done) = 1 then '' else 's' end
      || ' added. Nothing was traded.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end);
end;
$function$;

revoke all on function planning.approve_fx_exposure(uuid, uuid) from public, anon;
grant execute on function planning.approve_fx_exposure(uuid, uuid) to authenticated;

insert into planning.agent_registry (key, module, name, sensitivity) values
  ('bank_post_unmatched', 'Accounting', 'Bank lines to post', 'normal'),
  ('bank_rule_suggest', 'Accounting', 'Bank rules to add', 'normal'),
  ('idle_cash', 'Finance', 'Spare cash to move', 'owner'),
  ('fx_exposure', 'Finance', 'Currency exposure', 'owner')
on conflict (key) do nothing;

notify pgrst, 'reload schema';
