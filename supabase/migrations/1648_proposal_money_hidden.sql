-- 1648: Brain proposals no longer show money to members who may not see it.
-- planning.agents_overview returned every proposal (totals, item amounts, balances, prices, pay figures) and the
-- audit trail (proposal totals, spend caps) to any company member, and members could read planning.agent_proposals
-- and planning.agent_audit directly. Now:
--   * Owners, admins and accountants who are not denied accounting.view (the analytics.ceo_role rule, same as
--     planning.proposal_evidence in 1647) get exactly the same output as before.
--   * Everyone else gets the same shape with money keys removed at every depth, and any stored text that carries
--     money figures (titles, summaries, drafted emails, reasons, details) replaced by a neutral line.
--   * Direct select on planning.agent_proposals and planning.agent_audit is revoked from authenticated. No code reads
--     them directly; all access is through SECURITY DEFINER functions, which run as the owner and are unaffected.
-- Rules only, no AI.

create or replace function planning.proposal_money_scrub(j jsonb, p_strict boolean, p_key text default null)
returns jsonb
language plpgsql
immutable
set search_path to ''
as $$
declare
  money_keys constant text[] := array[
    'amount', 'base_amount', 'total', 'currency', 'balance', 'closing', 'lowest', 'opening_cash', 'if_missing',
    'exposure', 'limit', 'owed', 'overdue', 'cost', 'price', 'list_price', 'new_price', 'unit_price', 'avg_net',
    'floor', 'agreed', 'lost', 'freed', 'tied_up', 'billed_12m', 'spent_12m', 'value', 'salary', 'basic_salary',
    'gross', 'net', 'pay', 'daily_spend_cap', 'auto_approve_below', 'spend_limit'];
  text_keys constant text[] := array[
    'title', 'summary', 'body', 'detail', 'why', 'reasons', 'reason', 'subject', 'task', 'label', 'warning',
    'message', 'note', 'error', 'decision_note', 'reject_reason', 'text'];
  out jsonb; k text; v jsonb; s text;
begin
  if j is null then return null; end if;
  case jsonb_typeof(j)
    when 'object' then
      out := '{}';
      for k, v in select * from jsonb_each(j) loop
        if k = any(money_keys) then continue; end if;
        out := out || jsonb_build_object(k, planning.proposal_money_scrub(v, p_strict, k));
      end loop;
      return out;
    when 'array' then
      return coalesce((select jsonb_agg(planning.proposal_money_scrub(e, p_strict, p_key) order by n)
                         from jsonb_array_elements(j) with ordinality t(e, n)), '[]');
    when 'string' then
      if p_key is null or not (p_key = any(text_keys)) then return j; end if;
      s := j #>> '{}';
      if s ~ '\d[\d,]*\.\d{1,2}(\D|$)'                                -- 2350.00, 86.9
         or s ~ '[$€£¥₹]\s?\d' or s ~ '\m[A-Z]{3}(\s-?|)\d' or s ~ '\d\s?[A-Z]{3}\M'   -- $40, USD 40, 40 USD (not INV-0057)
         or (p_strict and s ~ '(^|[^A-Za-z0-9#/-])-?\d{3,}') then     -- 10254 (finance agents; not INV-0013, #1004)
        return to_jsonb('Hidden: includes money figures. Ask someone with finance access.'::text);
      end if;
      return j;
    else
      return j;
  end case;
end;
$$;

revoke all on function planning.proposal_money_scrub(jsonb, boolean, text) from public, anon, authenticated;

create or replace function planning.agents_overview(p_tenant uuid)
returns json
language plpgsql
stable security definer
set search_path to ''
as $$
declare
  result json; r text; fin boolean; j jsonb;
  strict_agents constant text[] := array['close', 'collections', 'chase', 'cashwatch', 'credit', 'billcheck', 'payready',
    'prepay', 'margin', 'purchasing', 'cfo', 'markdown', 'quotes', 'renewals', 'projburn', 'subsrisk', 'einvfail', 'shopship'];
begin
  r := planning.role_in(p_tenant);
  select json_build_object(
    'role', planning.role_in(p_tenant),
    'base', accounting.base_currency(p_tenant),
    'email_connected', accounting.email_connected(),
    'is_demo', coalesce(demo.is_demo_tenant(p_tenant), false),
    'settings', (select json_agg(json_build_object('agent', a, 'enabled', (planning.agent_setting(p_tenant, a)).enabled,
        'auto_run', (planning.agent_setting(p_tenant, a)).auto_run, 'spend_limit', (planning.agent_setting(p_tenant, a)).spend_limit,
        'last_run', (select max(at) from planning.agent_audit where tenant_id = p_tenant and agent = a and action in ('proposed', 'ran'))))
      from unnest(planning.agent_keys(true)) a),
    'proposals', coalesce((select json_agg(x order by x.created_at desc) from (
      select p.*, u.email as decided_by_email, c.email as created_by_email
      from planning.agent_proposals p left join auth.users u on u.id = p.decided_by left join auth.users c on c.id = p.created_by
      where p.tenant_id = p_tenant and (p.status = 'pending' or p.created_at > now() - interval '90 days')
      order by p.created_at desc limit 60) x), '[]'::json),
    'audit', coalesce((select json_agg(x order by x.at desc) from (
      select a.id, a.proposal_id, a.agent, a.at, a.actor_email, a.action, a.detail from planning.agent_audit a
      where a.tenant_id = p_tenant order by a.at desc limit 100) x), '[]'::json)
  ) into result;

  fin := r in ('owner', 'admin', 'accountant') and access.gate(p_tenant, 'accounting.view') <> 'deny';
  if fin then return result; end if;

  -- No money access: same shape, money removed. Settings (spend_limit) stay as before so saving settings is unchanged.
  j := result::jsonb;
  j := jsonb_set(j, '{proposals}', coalesce((select jsonb_agg(planning.proposal_money_scrub(e, coalesce(e->>'agent', '') = any(strict_agents)) order by n)
         from jsonb_array_elements(j->'proposals') with ordinality t(e, n)), '[]'));
  j := jsonb_set(j, '{audit}', coalesce((select jsonb_agg(planning.proposal_money_scrub(e, coalesce(e->>'agent', '') = any(strict_agents)) order by n)
         from jsonb_array_elements(j->'audit') with ordinality t(e, n)), '[]'));
  j := j || jsonb_build_object('can_see_money', false);
  return j::json;
end;
$$;

revoke all on function planning.agents_overview(uuid) from public, anon;
grant execute on function planning.agents_overview(uuid) to authenticated;

-- Direct reads closed: access only through the functions above
revoke select on planning.agent_proposals from authenticated;
revoke select on planning.agent_audit from authenticated;

notify pgrst, 'reload schema';
