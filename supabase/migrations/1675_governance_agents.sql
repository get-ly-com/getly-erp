-- 1675: four Brain agents for governance, access, data quality and fixed assets. Rules only, no AI.
--
--   policy_review_draft  Governance policies (grc.policy_docs, not retired, published at least once) whose review date
--                        has passed or falls in the next 30 days. Each item carries a change log of what changed
--                        since the policy was last published: country pack rule changes for the company's countries
--                        from core.country_pack_changes (1636) when that table exists; otherwise the log says pack
--                        history is not available. Policies are not linked to regulations anywhere in the ERP, so no
--                        regulation changes are listed (the log says so). Approving re-checks the date and adds a
--                        review to-do assigned to the policy owner (the approver when the owner is not a member),
--                        with the change log in it. It does not write a new draft or publish a version:
--                        grc.publish_policy publishes (it is not a draft step) and the draft text is the owner's.
--   sod_fix (owner)      Prepare-and-approve conflicts from public.access_levels (1651). Per conflict it proposes the
--                        smallest change: when other people can also approve, remove the approve permission from this
--                        person; when this person is the only approver, or is an owner, add a second approver and
--                        require approval by someone other than the preparer. Approving re-checks the conflict and
--                        adds a to-do with the exact change for the approver. It NEVER changes anyone's access.
--   dq_fix_list          Failing records from analytics.data_quality (1653), plus customers with taxed invoices and
--                        no tax number (1653 does not check that). Grouped by module and kind, in priority order:
--                        duplicates to merge, missing tax numbers on taxed customers, invalid emails, other issues.
--                        Records have no owner field, so grouping is by module. Approving re-checks and adds one to-do
--                        per group still failing. No existing function edits customer, supplier or employee emails,
--                        so there is no automatic fix item; everything is a to-do.
--   asset_capitalise (owner)  Posted bill lines (open, partial, paid) on an expense account (not depreciation),
--                        at or above the capitalisation threshold in base currency, whose description, item, category
--                        or account name looks like equipment (laptop, vehicle, machine, furniture, ...) and not like
--                        a consumable, service or repair. Threshold: the agent's spend limit in its settings, else
--                        1,000. Approving re-checks, registers the asset through accounting.register_asset (no cash
--                        posting) and posts a balanced reclass journal through accounting.create_journal_entry:
--                        debit the asset account, credit the expense account. The journal memo carries
--                        [cap:<bill>:<line>], so a line is never capitalised twice.
--
-- Each agent is a row in planning.agent_registry (scan_<key> finds work, approve_<key> runs after
-- planning.decide_agent has marked the proposal approved; 1655). Needs 1651, 1653, 1655. Additive only.
-- Undo: supabase/rollback/1675_governance_agents_down.sql

-- shared: load a proposal for an approve_ function; only after decide_agent marked it approved
create or replace function planning.gov_proposal(p_tenant uuid, p_proposal uuid, p_agent text)
returns planning.agent_proposals
language plpgsql
stable
set search_path to ''
as $function$
declare
  p planning.agent_proposals;
begin
  if auth.uid() is null then raise exception 'Sign in first' using errcode = '42501'; end if;
  perform accounting.require_manager(p_tenant);
  select * into p from planning.agent_proposals x where x.id = p_proposal and x.tenant_id = p_tenant and x.agent = p_agent;
  if not found then raise exception 'Proposal not found'; end if;
  if p.status <> 'approved' then raise exception 'Approve this from the agent''s proposal first'; end if;
  return p;
end;
$function$;

revoke all on function planning.gov_proposal(uuid, uuid, text) from public, anon, authenticated;

-- shared: drop items whose to-do is already open, so a scan does not propose the same thing again while it is being worked on
create or replace function planning.gov_without_open_tasks(p_tenant uuid, p_items jsonb)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  select coalesce(jsonb_agg(x), '[]'::jsonb) from jsonb_array_elements(p_items) x
  where not exists (select 1 from crm.activities a where a.tenant_id = p_tenant and a.kind = 'task' and a.done_at is null
                      and a.subject = left(coalesce(nullif(btrim(x->>'task'), ''), x->>'title', 'Follow up'), 200));
$function$;

revoke all on function planning.gov_without_open_tasks(uuid, jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- policy_review_draft
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.policy_review_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  r record;
  v_items jsonb := '[]'::jsonb;
  v_has_log boolean := to_regclass('core.country_pack_changes') is not null
                       and to_regprocedure('core.country_pack_tenant_codes(uuid)') is not null;
  v_log jsonb;
  v_text text;
begin
  for r in
    select d.id, d.title, d.category, d.review_on, d.current_version,
      case when d.owner_id is not null and exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = d.owner_id)
           then d.owner_id end as owner_id,
      coalesce((select max(v.published_at) from grc.policy_doc_versions v where v.policy_id = d.id), d.created_at) as since
    from grc.policy_docs d
    where d.tenant_id = p_tenant and d.status <> 'retired' and d.current_version > 0
      and d.review_on is not null and d.review_on <= current_date + 30
    order by d.review_on, d.title
  loop
    v_log := '[]'::jsonb;
    if v_has_log then
      execute $q$
        select coalesce(jsonb_agg(jsonb_build_object('code', c.code, 'changed_at', c.changed_at,
                 'version', concat_ws(' to ', 'v' || c.old_version, 'v' || c.new_version),
                 'lines', (select coalesce(jsonb_agg(concat_ws(': ', e->>'label', e->>'kind')), '[]'::jsonb) from jsonb_array_elements(c.changes) e))
               order by c.changed_at), '[]'::jsonb)
        from core.country_pack_changes c join core.country_pack_tenant_codes($1) t on t.code = c.code
        where not c.is_baseline and c.changed_at > $2 $q$
        into v_log using p_tenant, r.since;
    end if;
    v_text := 'Change log since version ' || r.current_version || ' (' || to_char(r.since, 'FMDD Mon YYYY') || '):' || chr(10)
      || case when not v_has_log then '- Country pack history is not available, so pack rule changes cannot be listed.'
              when jsonb_array_length(v_log) = 0 then '- No country pack rule changes for your countries since then.'
              else (select string_agg('- ' || (x->>'code') || ' pack ' || (x->>'version') || ' on ' || to_char((x->>'changed_at')::timestamptz, 'FMDD Mon YYYY')
                          || coalesce(': ' || (select string_agg(l, '; ') from jsonb_array_elements_text(x->'lines') l), ''), chr(10))
                    from jsonb_array_elements(v_log) x) end
      || chr(10) || '- Policies are not linked to regulations in Get-ly, so regulation changes are not listed.';
    v_items := v_items || jsonb_build_object(
      'key', 'policy:' || r.id || ':' || r.review_on, 'policy_id', r.id, 'policy', r.title, 'category', r.category,
      'review_on', r.review_on, 'overdue', r.review_on < current_date, 'version', r.current_version, 'owner_id', r.owner_id,
      'owner', case when r.owner_id is not null then grc.person_name(r.owner_id) end,
      'pack_changes', v_log, 'change_log', v_text,
      'title', 'Review policy: ' || r.title,
      'task', left('Review policy: ' || r.title, 200),
      'why', case when r.review_on < current_date then 'Review was due ' else 'Review is due ' end || to_char(r.review_on, 'FMDD Mon YYYY')
        || '. ' || case when not v_has_log then 'Country pack history is not available, so pack changes are not listed.'
                        when jsonb_array_length(v_log) > 0 then jsonb_array_length(v_log) || ' country pack change(s) since it was last published.'
                        else 'No country pack changes since it was last published.' end,
      'warning', case when r.owner_id is null then 'No owner in your team, so the review goes to whoever approves' end,
      'due_in_days', greatest(r.review_on - current_date, 1),
      'link', '/dashboard/governance/policies/' || r.id);
  end loop;
  return v_items;
end;
$function$;

revoke all on function planning.policy_review_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_policy_review_draft(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.gov_without_open_tasks(p_tenant, planning.policy_review_candidates(p_tenant));
  n := jsonb_array_length(items);
  total := 0;
  title := case when n = 0 then 'No policy reviews due'
                when n = 1 then '1 policy review due'
                else n || ' policy reviews due' end;
  summary := 'Published policies whose review date has passed or is in the next 30 days, each with a change log of country '
    || 'pack rule changes since it was last published. Approving adds a review to-do for each policy owner with the change '
    || 'log. The policy text is not changed and nothing is published.';
  return next;
end;
$function$;

revoke all on function planning.scan_policy_review_draft(uuid) from public, anon, authenticated;

create or replace function planning.approve_policy_review_draft(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.gov_proposal(p_tenant, p_proposal, 'policy_review_draft');
  c jsonb := planning.policy_review_candidates(p_tenant);
  it jsonb; cur jsonb;
  v_made jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
  v_owner uuid; v_subj text;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select y into cur from jsonb_array_elements(c) y where y->>'policy_id' = it->>'policy_id';
    if cur is null then
      v_skipped := v_skipped || jsonb_build_object('policy', it->>'policy', 'reason', 'no longer due for review'); continue;
    end if;
    v_subj := cur->>'task';
    if exists (select 1 from crm.activities a where a.tenant_id = p_tenant and a.kind = 'task' and a.done_at is null and a.subject = v_subj) then
      v_skipped := v_skipped || jsonb_build_object('policy', cur->>'policy', 'reason', 'review already on the to-do list'); continue;
    end if;
    v_owner := coalesce((cur->>'owner_id')::uuid, auth.uid());
    insert into crm.activities (tenant_id, kind, subject, body, due_on, owner_id, created_by)
    values (p_tenant, 'task', v_subj,
      (cur->>'why') || chr(10) || chr(10) || (cur->>'change_log') || chr(10) || chr(10)
        || 'Update the draft if needed and publish a new version from the policy page.' || chr(10)
        || 'Open: ' || (cur->>'link') || chr(10) || 'From the policy_review_draft agent.',
      current_date + (cur->>'due_in_days')::int, v_owner, auth.uid());
    v_made := v_made || jsonb_build_object('policy_id', cur->>'policy_id', 'policy', cur->>'policy', 'owner_id', v_owner);
  end loop;
  return jsonb_build_object('ok', true, 'agent', 'policy_review_draft', 'tasks', v_made, 'skipped', v_skipped,
    'message', jsonb_array_length(v_made) || ' policy review' || case when jsonb_array_length(v_made) = 1 then '' else 's' end
      || ' added to the owners'' to-do lists.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end);
end;
$function$;

revoke all on function planning.approve_policy_review_draft(uuid, uuid) from public, anon;
grant execute on function planning.approve_policy_review_draft(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- sod_fix
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.sod_fix_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  a jsonb;
begin
  if to_regprocedure('public.access_levels(uuid)') is null then return '[]'::jsonb; end if;
  execute 'select public.access_levels($1)' into a using p_tenant;
  return (
    with v as (
      select x as c from jsonb_array_elements(coalesce(a->'violations'->'prepare_and_approve', '[]'::jsonb)) x
    ), z as (
      select v.c, act,
        (select count(*) from jsonb_array_elements(a->'levels') l
          where l->>'action' = v.c->>'action' and (l->>'approve')::boolean) as approvers,
        (select l->>'base_role' from jsonb_array_elements(a->'levels') l
          where l->>'action' = v.c->>'action' and l->>'user_id' = v.c->>'user_id' limit 1) as base_role
      from v
      left join lateral (select y from jsonb_array_elements(a->'actions') y where y->>'key' = v.c->>'action' limit 1) q(act) on true
    ), m as (
      select z.*, case when z.base_role = 'owner' or z.approvers <= 1 then 'add_approver' else 'remove_approve' end as fix from z
    )
    select coalesce(jsonb_agg(jsonb_build_object(
        'key', 'sod:' || (c->>'user_id') || ':' || (c->>'action'), 'user_id', c->>'user_id', 'email', c->>'email',
        'base_role', base_role, 'action', c->>'action', 'label', c->>'label', 'approvers', approvers, 'fix', fix,
        'permission', act->>'approve', 'prepare_permissions', act->'prepare',
        'title', case when fix = 'remove_approve' then 'Remove approve on ' || lower(c->>'label') || ' from ' || coalesce(c->>'email', 'this person')
                      else 'Add a second approver for ' || lower(c->>'label') end,
        'task', left(case when fix = 'remove_approve'
                 then 'Access: remove ' || (act->>'approve') || ' from ' || coalesce(c->>'email', c->>'user_id')
                 else 'Access: add a second approver for ' || lower(c->>'label') || ' (' || (act->>'approve') || ')' end, 200),
        'why', coalesce(c->>'email', 'This person') || ' can both prepare and approve ' || lower(c->>'label') || '. '
          || case when fix = 'remove_approve'
               then (approvers - 1) || ' other person(s) can approve, so removing ' || (act->>'approve') || ' from this person (by role or exception in Access) keeps them preparing and others approving.'
               else 'They are ' || case when base_role = 'owner' then 'an owner' else 'the only approver' end
                 || ', so give ' || (act->>'approve') || ' to a second person and require approval by someone other than the preparer.' end
          || ' Get-ly does not change anyone''s access automatically: make this change yourself in Access.',
        'risk', c->>'risk', 'due_in_days', 3, 'link', '/dashboard/settings/access')
      order by c->>'email', c->>'action'), '[]'::jsonb)
    from m);
end;
$function$;

revoke all on function planning.sod_fix_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_sod_fix(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.gov_without_open_tasks(p_tenant, planning.sod_fix_candidates(p_tenant));
  n := jsonb_array_length(items);
  total := 0;
  title := case when n = 0 then 'Nobody can both prepare and approve the same action'
                when n = 1 then '1 prepare-and-approve conflict to fix'
                else n || ' prepare-and-approve conflicts to fix' end;
  summary := 'People who can both prepare and approve payments, payroll, tax returns, contracts, journals, refunds or access '
    || 'changes, each with the smallest change that separates the two. Approving adds a to-do with the exact change. '
    || 'Get-ly never changes anyone''s access automatically.';
  return next;
end;
$function$;

revoke all on function planning.scan_sod_fix(uuid) from public, anon, authenticated;

create or replace function planning.approve_sod_fix(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.gov_proposal(p_tenant, p_proposal, 'sod_fix');
  c jsonb := planning.sod_fix_candidates(p_tenant);
  it jsonb; cur jsonb;
  v_tasks jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
  t jsonb := null;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select y into cur from jsonb_array_elements(c) y where y->>'key' = it->>'key';
    if cur is null then
      v_skipped := v_skipped || jsonb_build_object('email', it->>'email', 'action', it->>'action', 'reason', 'conflict already fixed'); continue;
    end if;
    v_tasks := v_tasks || cur;
  end loop;
  if jsonb_array_length(v_tasks) > 0 then
    t := planning.act_registry(p_tenant, v_tasks, '{}', 'sod_fix');
  end if;
  return jsonb_build_object('ok', true, 'agent', 'sod_fix', 'tasks', t, 'skipped', v_skipped, 'access_changed', false,
    'message', coalesce(t->>'message', 'No to-do added.')
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' already fixed.' else '' end
      || ' Nobody''s access was changed; make each change yourself in Access.');
end;
$function$;

revoke all on function planning.approve_sod_fix(uuid, uuid) from public, anon;
grant execute on function planning.approve_sod_fix(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- dq_fix_list
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.dq_fix_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  d jsonb;
begin
  if to_regprocedure('analytics.data_quality(uuid)') is null then return '[]'::jsonb; end if;
  execute 'select analytics.data_quality($1)' into d using p_tenant;
  return (
    with f as (
      select e->>'key' as ent, e->>'label' as module, r, iss
      from jsonb_array_elements(coalesce(d->'entities', '[]'::jsonb)) e,
           jsonb_array_elements(coalesce(e->'failing', '[]'::jsonb)) r,
           jsonb_array_elements_text(coalesce(r->'issues', '[]'::jsonb)) iss
      union all
      select 'customers', 'Customers', jsonb_build_object('id', c.id, 'label', coalesce(nullif(trim(c.name), ''), '(no name)'),
               'link', '/dashboard/accounting/customers'), 'Taxed invoices but no tax number'
      from accounting.customers c
      where c.tenant_id = p_tenant and coalesce(trim(c.tax_number), '') = ''
        and exists (select 1 from accounting.invoices i where i.tenant_id = p_tenant and i.customer_id = c.id
                      and i.status not in ('void', 'draft') and coalesce(i.tax_amount, 0) > 0)
    ), k as (
      select f.*, case when iss like 'Same %' then 'duplicate'
                       when iss = 'Taxed invoices but no tax number' then 'missing_tax'
                       when iss ilike '%email is not valid' then 'bad_email'
                       else 'other' end as kind
      from f
    ), g as (
      select ent, module, kind, count(distinct r->>'id') as n,
        jsonb_agg(distinct jsonb_build_object('id', r->>'id', 'label', r->>'label', 'link', r->>'link', 'issue', iss)) as recs,
        string_agg(distinct iss, '; ') as issues
      from k group by 1, 2, 3
    )
    select coalesce(jsonb_agg(jsonb_build_object(
        'key', 'dq:' || ent || ':' || kind, 'module', module, 'entity', ent, 'kind', kind, 'count', n,
        'priority', case kind when 'duplicate' then 1 when 'missing_tax' then 2 when 'bad_email' then 3 else 4 end,
        'records', (select jsonb_agg(x) from (select x from jsonb_array_elements(recs) x order by x->>'label' limit 20) q),
        'auto_fix', null,
        'title', case kind when 'duplicate' then 'Merge duplicate ' || lower(module)
                           when 'missing_tax' then 'Add tax numbers to taxed customers'
                           when 'bad_email' then 'Fix invalid emails on ' || lower(module)
                           else 'Fix other data issues on ' || lower(module) end || ' (' || n || ')',
        'task', left('Data quality: ' || case kind when 'duplicate' then 'merge duplicate ' || lower(module)
                           when 'missing_tax' then 'add tax numbers to taxed customers'
                           when 'bad_email' then 'fix invalid emails on ' || lower(module)
                           else 'fix other issues on ' || lower(module) end, 200),
        'why', n || ' record' || case when n = 1 then '' else 's' end || ' (' || issues || '): '
          || (select string_agg(q.l, ', ') from (select distinct x->>'label' as l from jsonb_array_elements(recs) x order by 1 limit 10) q)
          || case when n > 10 then ' and more' else '' end || '. No automatic fix: correct these by hand.',
        'due_in_days', case kind when 'duplicate' then 2 when 'missing_tax' then 3 when 'bad_email' then 5 else 10 end,
        'link', (select x->>'link' from jsonb_array_elements(recs) x limit 1))
      order by case kind when 'duplicate' then 1 when 'missing_tax' then 2 when 'bad_email' then 3 else 4 end, module), '[]'::jsonb)
    from g);
end;
$function$;

revoke all on function planning.dq_fix_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_dq_fix_list(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.gov_without_open_tasks(p_tenant, planning.dq_fix_candidates(p_tenant));
  n := jsonb_array_length(items);
  total := coalesce((select sum((x->>'count')::numeric) from jsonb_array_elements(items) x), 0);
  title := case when n = 0 then 'No data quality fixes to make'
                when n = 1 then '1 data quality fix list'
                else n || ' data quality fix lists' end;
  summary := 'Records failing the data quality checks, grouped by module, most important first: duplicates to merge, taxed '
    || 'customers with no tax number, invalid emails, then everything else. Approving adds a to-do per group. Nothing is '
    || 'changed automatically.';
  return next;
end;
$function$;

revoke all on function planning.scan_dq_fix_list(uuid) from public, anon, authenticated;

create or replace function planning.approve_dq_fix_list(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.gov_proposal(p_tenant, p_proposal, 'dq_fix_list');
  c jsonb := planning.dq_fix_candidates(p_tenant);
  it jsonb; cur jsonb;
  v_tasks jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
  t jsonb := null;
begin
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select y into cur from jsonb_array_elements(c) y where y->>'key' = it->>'key';
    if cur is null then
      v_skipped := v_skipped || jsonb_build_object('title', it->>'title', 'reason', 'already fixed'); continue;
    end if;
    v_tasks := v_tasks || cur;
  end loop;
  if jsonb_array_length(v_tasks) > 0 then
    t := planning.act_registry(p_tenant, v_tasks, '{}', 'dq_fix_list');
  end if;
  return jsonb_build_object('ok', true, 'agent', 'dq_fix_list', 'tasks', t, 'skipped', v_skipped, 'auto_fixed', 0,
    'message', coalesce(t->>'message', 'No to-do added.')
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' already fixed.' else '' end);
end;
$function$;

revoke all on function planning.approve_dq_fix_list(uuid, uuid) from public, anon;
grant execute on function planning.approve_dq_fix_list(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- asset_capitalise
-- ---------------------------------------------------------------------------------------------------------------
create or replace function planning.asset_cap_threshold(p_tenant uuid)
returns numeric
language sql
stable
set search_path to ''
as $function$
  select coalesce((select s.spend_limit from planning.agent_settings s
                    where s.tenant_id = p_tenant and s.agent = 'asset_capitalise' and s.spend_limit > 0), 1000)::numeric;
$function$;

revoke all on function planning.asset_cap_threshold(uuid) from public, anon, authenticated;

create or replace function planning.asset_cap_candidates(p_tenant uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with l as (
    select b.id as bill_id, coalesce(b.bill_number, b.vendor_ref) as bill_number, b.bill_date, b.vendor_id,
      x.ord - 1 as idx, x.l,
      round(coalesce((x.l->>'amount')::numeric, (x.l->>'quantity')::numeric * (x.l->>'unit_price')::numeric, 0), 2) as amount,
      coalesce(nullif(b.exchange_rate, 0), 1) as rate
    from accounting.bills b, jsonb_array_elements(b.line_items) with ordinality x(l, ord)
    where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid')
      and coalesce(x.l->>'account_id', '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      and coalesce(x.l->>'amount', x.l->>'unit_price', '') ~ '^-?\d+(\.\d+)?$'
  ), z as (
    select l.*, a.id as account_id, a.code, a.name as account, i.name as item, cat.name as category, v.name as vendor,
      lower(concat_ws(' ', l.l->>'description', i.name, cat.name, a.name)) as hay
    from l
    join accounting.accounts a on a.id = (l.l->>'account_id')::uuid and a.tenant_id = p_tenant and a.type = 'expense'
    left join inventory.items i on (l.l->>'item_id') ~* '^[0-9a-f-]{36}$' and i.id = (l.l->>'item_id')::uuid and i.tenant_id = p_tenant
    left join inventory.categories cat on cat.id = i.category_id and cat.tenant_id = p_tenant
    left join accounting.vendors v on v.id = l.vendor_id
    where a.id is distinct from accounting.account_by_code(p_tenant, '6100')
      and round(l.amount * l.rate, 2) >= planning.asset_cap_threshold(p_tenant)
  ), m as (
    select z.*,
      case when z.hay ~ '(vehicle|\mvan\M|truck|\mcar\M|forklift|trailer)' then 60
           when z.hay ~ '(furniture|\mdesk|cabinet|shelving|racking)' then 84
           when z.hay ~ '(machine|machinery|equipment|oven|fridge|refrigerat|freezer|generator|compressor|air ?condition)' then 84
           else 36 end as life_months
    from z
    where z.hay ~ '(laptop|computer|\mpc\M|server|printer|copier|scanner|monitor|tablet|camera|projector|vehicle|\mvan\M|truck|\mcar\M|forklift|trailer|machine|machinery|equipment|oven|fridge|refrigerat|freezer|generator|compressor|air ?condition|furniture|\mdesk|cabinet|shelving|racking|fixed asset|capital)'
      and z.hay !~ '(consumable|supplies|stationery|paper|\mink\M|toner|glove|sanitiz|cleaning|repair|maintenance|service|servicing|subscription|licen[cs]e|rent|fuel|hire|lease|spare part|parts\M)'
      and not exists (select 1 from accounting.journal_entries je where je.tenant_id = p_tenant
                        and je.memo like '%[cap:' || z.bill_id || ':' || z.idx || ']%')
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', 'cap:' || m.bill_id || ':' || m.idx, 'bill_id', m.bill_id, 'line', m.idx, 'bill_number', m.bill_number,
      'bill_date', m.bill_date, 'vendor', m.vendor, 'description', coalesce(m.l->>'description', m.item, m.account),
      'expense_account_id', m.account_id, 'expense_account', m.code || ' ' || m.account,
      'asset_account_id', accounting.account_by_code(p_tenant, '1500'),
      'amount', m.amount, 'base_amount', round(m.amount * m.rate, 2), 'threshold', planning.asset_cap_threshold(p_tenant),
      'life_months', m.life_months,
      'journal', jsonb_build_array(
        jsonb_build_object('account', '1500 asset account', 'debit', round(m.amount * m.rate, 2)),
        jsonb_build_object('account', m.code || ' ' || m.account, 'credit', round(m.amount * m.rate, 2))),
      'title', 'Capitalise ' || left(coalesce(m.l->>'description', m.item, 'bill line'), 80) || coalesce(' on ' || m.bill_number, ''),
      'why', coalesce(m.l->>'description', m.item, 'A bill line') || ' (' || round(m.amount * m.rate, 2) || ') was posted to expense account '
        || m.code || ' ' || m.account || ', at or above your capitalisation threshold of ' || planning.asset_cap_threshold(p_tenant)
        || '. It looks like equipment, so it belongs on the balance sheet and is depreciated over ' || m.life_months || ' months.',
      'warning', case when accounting.account_by_code(p_tenant, '1500') is null then 'No 1500 fixed asset account, so this gets a to-do instead' end,
      'link', '/dashboard/accounting/bills') order by m.bill_date, m.bill_number, m.idx), '[]'::jsonb)
  from m;
$function$;

revoke all on function planning.asset_cap_candidates(uuid) from public, anon, authenticated;

create or replace function planning.scan_asset_capitalise(p_tenant uuid)
returns table(items jsonb, total numeric, title text, summary text)
language plpgsql
stable
set search_path to ''
as $function$
declare n int;
begin
  items := planning.asset_cap_candidates(p_tenant);
  n := jsonb_array_length(items);
  total := coalesce((select sum((x->>'base_amount')::numeric) from jsonb_array_elements(items) x), 0);
  title := case when n = 0 then 'No equipment bought on expense accounts'
                when n = 1 then '1 purchase to capitalise'
                else n || ' purchases to capitalise' end;
  summary := 'Posted bill lines on expense accounts, at or above your capitalisation threshold of ' || planning.asset_cap_threshold(p_tenant)
    || ', that look like equipment rather than consumables or services. Approving adds each to the asset register and posts a '
    || 'reclass journal (debit fixed assets, credit the expense account). A line is never capitalised twice.';
  return next;
end;
$function$;

revoke all on function planning.scan_asset_capitalise(uuid) from public, anon, authenticated;

create or replace function planning.approve_asset_capitalise(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.gov_proposal(p_tenant, p_proposal, 'asset_capitalise');
  c jsonb := planning.asset_cap_candidates(p_tenant);
  it jsonb; cur jsonb;
  v_asset uuid; v_entry uuid; v_acct uuid; v_date date; v_lock date; v_amt numeric;
  v_made jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb; v_tasks jsonb := '[]'::jsonb;
  t jsonb := null;
begin
  select s.lock_date into v_lock from accounting.settings s where s.tenant_id = p_tenant;
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}'))) loop
    select y into cur from jsonb_array_elements(c) y where y->>'key' = it->>'key';
    if cur is null then
      v_skipped := v_skipped || jsonb_build_object('description', it->>'description', 'reason', 'already capitalised or no longer qualifies'); continue;
    end if;
    if cur->>'asset_account_id' is null then
      v_tasks := v_tasks || jsonb_build_object('key', cur->>'key', 'task', left('Capitalise ' || (cur->>'description') || ' by hand', 200),
        'why', (cur->>'why') || ' There is no 1500 fixed asset account to post it to.', 'link', cur->>'link', 'due_in_days', 7);
      continue;
    end if;
    perform pg_advisory_xact_lock(hashtext(cur->>'key'));
    if exists (select 1 from accounting.journal_entries je where je.tenant_id = p_tenant and je.memo like '%[' || (cur->>'key') || ']%') then
      v_skipped := v_skipped || jsonb_build_object('description', cur->>'description', 'reason', 'already capitalised'); continue;
    end if;
    v_amt := (cur->>'base_amount')::numeric;
    v_date := (cur->>'bill_date')::date;
    if v_lock is not null and v_date <= v_lock then v_date := greatest(current_date, v_lock + 1); end if;
    v_asset := accounting.register_asset(p_tenant, left(cur->>'description', 200), v_amt, 0, (cur->>'life_months')::int,
      (cur->>'bill_date')::date, null);
    select a.asset_account_id into v_acct from accounting.fixed_assets a where a.id = v_asset;
    v_entry := accounting.create_journal_entry(p_tenant, v_date,
      left('Capitalise ' || (cur->>'description') || coalesce(' from bill ' || (cur->>'bill_number'), ''), 180) || ' [' || (cur->>'key') || ']',
      jsonb_build_array(
        jsonb_build_object('account_id', v_acct, 'debit', v_amt, 'credit', 0),
        jsonb_build_object('account_id', cur->>'expense_account_id', 'debit', 0, 'credit', v_amt)));
    v_made := v_made || jsonb_build_object('asset_id', v_asset, 'entry_id', v_entry, 'description', cur->>'description',
      'amount', v_amt, 'date', v_date, 'life_months', (cur->>'life_months')::int);
  end loop;
  if jsonb_array_length(v_tasks) > 0 then
    t := planning.act_registry(p_tenant, v_tasks, '{}', 'asset_capitalise');
  end if;
  return jsonb_build_object('ok', true, 'agent', 'asset_capitalise', 'assets', v_made, 'skipped', v_skipped, 'tasks', t,
    'message', jsonb_array_length(v_made) || ' asset' || case when jsonb_array_length(v_made) = 1 then '' else 's' end
      || ' added to the register with a reclass journal.'
      || case when jsonb_array_length(v_skipped) > 0 then ' ' || jsonb_array_length(v_skipped) || ' skipped.' else '' end
      || case when jsonb_array_length(v_tasks) > 0 then ' ' || (t->>'message') else '' end);
end;
$function$;

revoke all on function planning.approve_asset_capitalise(uuid, uuid) from public, anon;
grant execute on function planning.approve_asset_capitalise(uuid, uuid) to authenticated;

insert into planning.agent_registry (key, module, name, sensitivity) values
  ('policy_review_draft', 'Governance', 'Policy reviews due', 'normal'),
  ('sod_fix', 'Access', 'Prepare-and-approve conflicts to fix', 'owner'),
  ('dq_fix_list', 'Data quality', 'Data quality fix list', 'normal'),
  ('asset_capitalise', 'Accounting', 'Equipment to capitalise', 'owner')
on conflict (key) do nothing;

notify pgrst, 'reload schema';
