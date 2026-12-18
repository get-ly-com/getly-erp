-- 8530 Playbook review that suggests the fix (Ironclad gap plan, phase 4; docs/CONTRACTS-IRONCLAD-GAPS-PLAN.md).
--
-- "Open the other side's draft and it tells me what's off-playbook and gives me our fallback wording in one click."
-- Builds on the clause playbook from 1598 (fallback wording, "never accept" lines, needs approval) and adds:
--   limits       number rules per clause, e.g. liability cap in months: 12 is our position, up to 24 is the fallback,
--                more is a walk-away. Units: days, months, years, percent, times, amount.
--   match_words  words that find the clause in a contract that isn't from our template (the other side's paper)
--   required     flag the clause red when it's missing from any contract, not only template ones
--   approver_id  who must approve when this clause is red; added to the approval steps when the contract is sent
-- revenue.contract_playbook_review grades each clause on the current text, so it runs on every new version:
--   green   our standard wording, or every number within our position
--   amber   the fallback wording, a number between our position and the fallback, or wording changed with no numbers to check
--   red     a "never accept" phrase, a number past the fallback, or a required clause missing
-- revenue.contract_playbook_fix turns "Use our wording" into a tracked change (8520), so it's accepted or rejected
-- like any other, and the other side sees it in their link. Rules only, no AI.
-- Additive only. Undo: drop trigger contracts_playbook_approver on revenue.contracts;
--   drop function revenue.playbook_numbers(text, text), revenue.playbook_passage(text, text, text),
--   revenue.contract_playbook_review(uuid, uuid), revenue.contract_playbook_fix(uuid, uuid, uuid, text),
--   revenue.save_clause_limits(uuid, uuid, jsonb), revenue.contracts_playbook_approver();
--   alter table revenue.clause_playbooks drop column limits, match_words, required, approver_id;

alter table revenue.clause_playbooks add column if not exists limits jsonb not null default '[]'::jsonb
  check (jsonb_typeof(limits) = 'array' and jsonb_array_length(limits) <= 10);
alter table revenue.clause_playbooks add column if not exists match_words text check (match_words is null or length(match_words) <= 500);
alter table revenue.clause_playbooks add column if not exists required boolean not null default false;
alter table revenue.clause_playbooks add column if not exists approver_id uuid references auth.users(id) on delete set null;

-- A playbook fix replaces a whole clause, which can be longer than a selection from the link (still 1,000 there).
alter table docs.contract_comments drop constraint if exists contract_comments_anchor_check;
alter table docs.contract_comments add constraint contract_comments_anchor_check check (length(anchor) <= 20000);
alter table docs.contract_comments drop constraint if exists contract_comments_suggestion_check;
alter table docs.contract_comments add constraint contract_comments_suggestion_check check (length(suggestion) <= 24000);

-- Every number in p_text written with the unit, e.g. "thirty (30) days", "15%", "2x", "USD 1,000,000".
create or replace function revenue.playbook_numbers(p_text text, p_unit text)
returns numeric[] language plpgsql immutable set search_path = '' as $$
declare
  v_re text;
  m text[];
  v_out numeric[] := '{}';
begin
  v_re := case p_unit
    when 'days' then '\(?(\d+(?:\.\d+)?)\)?\s*(?:business\s+|calendar\s+|working\s+)?days?\M'
    when 'months' then '\(?(\d+(?:\.\d+)?)\)?\s*months?\M'
    when 'years' then '\(?(\d+(?:\.\d+)?)\)?\s*years?\M'
    when 'percent' then '(\d+(?:\.\d+)?)\s*(?:%|per\s?cent)'
    when 'times' then '(\d+(?:\.\d+)?)\s*(?:x|times)\M'
    when 'amount' then '(?:[$€£]|\m(?:usd|eur|gbp|aed|sar|inr|pkr)\M)\s?(\d[\d,]*(?:\.\d+)?)'
  end;
  if v_re is null or p_text is null then return v_out; end if;
  for m in select regexp_matches(lower(p_text), v_re, 'g') loop
    v_out := v_out || replace(m[1], ',', '')::numeric;
  end loop;
  return v_out;
exception when others then
  return v_out;
end;
$$;

-- The passage of the contract that is this clause: the text under its numbered heading, else the first paragraph
-- holding one of the match words. Always an exact piece of p_body, so it can be a tracked change.
create or replace function revenue.playbook_passage(p_body text, p_title text, p_words text)
returns text language plpgsql immutable set search_path = '' as $$
declare
  v text;
  w text;
begin
  v := revenue.clause_section(p_body, p_title);
  -- Stop at a blank line unless the next paragraph is a sub-point (4.1, (a), a)), so unnumbered text after it isn't swallowed
  v := btrim(regexp_replace(v, '\n[ \t]*\n(?![ \t]*([0-9]+\.[0-9]+|\([a-z0-9]+\)|[a-z]\)))[\s\S]*$', ''), E' \t\r\n');
  if v is not null and v <> '' and strpos(p_body, v) > 0 then return v; end if;
  for w in select btrim(x) from regexp_split_to_table(coalesce(p_words, ''), ',') x where btrim(x) <> '' loop
    select btrim(par, E' \t\r\n') into v from regexp_split_to_table(p_body, '\n[ \t]*\n') with ordinality as t(par, n)
      where strpos(lower(par), lower(w)) > 0 order by n limit 1;
    if v is not null and v <> '' and strpos(p_body, v) > 0 then return v; end if;
  end loop;
  return null;
exception when others then
  return null;
end;
$$;

-- Clause by clause: green, amber or red against the playbook, with our wording ready to suggest.
create or replace function revenue.contract_playbook_review(p_tenant uuid, p_contract uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  c revenue.contracts;
  t revenue.contract_templates;
  v_vars jsonb;
  v_norm text;
  k record;
  l jsonb;
  v_passage text;
  v_grade text;
  v_reason text;
  v_lg text;
  v_vals numeric[];
  v_worst numeric;
  v_hits jsonb;
  v_items jsonb := '[]'::jsonb;
  v_phrase text;
begin
  perform revenue.require_reader(p_tenant);
  select * into c from revenue.contracts where id = p_contract and tenant_id = p_tenant;
  if not found then raise exception 'Contract not found'; end if;
  select * into t from revenue.contract_templates where id = c.template_id and tenant_id = p_tenant;
  v_vars := coalesce(c.variables, '{}'::jsonb) || revenue.standard_vars(p_tenant, jsonb_build_object(
    'counterparty', c.counterparty, 'start_date', c.start_date, 'end_date', c.end_date, 'value', c.value,
    'currency', c.currency, 'notice_days', c.notice_days, 'renewal_months', c.renewal_months));
  v_norm := revenue.clause_text_norm(c.body);

  -- The template's clauses, plus every clause the company has a playbook for
  for k in
    select cl.id, cl.title, cl.body as raw, revenue.fill(cl.body, v_vars) as ours,
      revenue.fill(p.fallback, v_vars) as fallback, p.red_lines, coalesce(p.limits, '[]'::jsonb) as limits, p.match_words,
      coalesce(p.required, false) or cl.id = any(coalesce(t.clause_ids, '{}')) as required, p.approver_id,
      (select coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), u.email) from auth.users u where u.id = p.approver_id) as approver,
      coalesce(array_position(t.clause_ids, cl.id), 1000) as n
    from revenue.clauses cl
    left join revenue.clause_playbooks p on p.clause_id = cl.id and p.tenant_id = p_tenant
    where cl.tenant_id = p_tenant and (cl.id = any(coalesce(t.clause_ids, '{}')) or p.clause_id is not null)
    order by 12, cl.title
  loop
    v_passage := revenue.playbook_passage(c.body, k.title, k.match_words);
    v_grade := null; v_reason := null; v_hits := '[]'::jsonb;
    if v_passage is null then
      if revenue.clause_text_matches(v_norm, k.ours) then v_grade := 'green'; v_reason := 'Our standard wording';
      elsif k.fallback is not null and revenue.clause_text_matches(v_norm, k.fallback) then v_grade := 'amber'; v_reason := 'Our fallback wording';
      elsif k.required then v_grade := 'red'; v_reason := 'Missing';
      else continue; -- not in this contract and not required: nothing to say
      end if;
    else
      -- Never-accept phrases (one per line or sentence)
      for v_phrase in select btrim(x, E' \t\r\n.') from regexp_split_to_table(coalesce(k.red_lines, ''), '[\n;.]') x loop
        if length(v_phrase) >= 4 and strpos(revenue.clause_text_norm(v_passage), revenue.clause_text_norm(v_phrase)) > 0 then
          v_grade := 'red'; v_reason := 'Has "' || v_phrase || '", which we never accept'; exit;
        end if;
      end loop;
      if v_grade is null and revenue.clause_text_matches(revenue.clause_text_norm(v_passage), k.ours) then
        v_grade := 'green'; v_reason := 'Our standard wording';
      end if;
      if v_grade is null and k.fallback is not null and revenue.clause_text_matches(revenue.clause_text_norm(v_passage), k.fallback) then
        v_grade := 'amber'; v_reason := 'Our fallback wording';
      end if;
      -- Number limits: the worst number in the passage decides
      for l in select * from jsonb_array_elements(k.limits) loop
        v_vals := revenue.playbook_numbers(v_passage, l->>'unit');
        if cardinality(v_vals) = 0 then continue; end if;
        v_worst := case when l->>'better' = 'higher' then (select min(x) from unnest(v_vals) x) else (select max(x) from unnest(v_vals) x) end;
        v_lg := case
          when (l->>'better' = 'higher' and v_worst >= (l->>'preferred')::numeric) or (coalesce(l->>'better', 'lower') = 'lower' and v_worst <= (l->>'preferred')::numeric) then 'green'
          when l ? 'fallback' and ((l->>'better' = 'higher' and v_worst >= (l->>'fallback')::numeric) or (coalesce(l->>'better', 'lower') = 'lower' and v_worst <= (l->>'fallback')::numeric)) then 'amber'
          else 'red' end;
        v_hits := v_hits || jsonb_build_object('what', l->>'what', 'unit', l->>'unit', 'found', v_worst,
          'preferred', (l->>'preferred')::numeric, 'fallback', l->'fallback', 'grade', v_lg);
      end loop;
      if v_grade is null or v_grade <> 'red' then
        if exists (select 1 from jsonb_array_elements(v_hits) h where h->>'grade' = 'red') then
          v_grade := 'red';
          select coalesce(h->>'what', 'A number') || ' is ' || (h->>'found') || ' ' || (h->>'unit') || ', past our fallback of ' || coalesce(h->>'fallback', h->>'preferred')
            into v_reason from jsonb_array_elements(v_hits) h where h->>'grade' = 'red' limit 1;
        elsif v_grade is null and exists (select 1 from jsonb_array_elements(v_hits) h where h->>'grade' = 'amber') then
          v_grade := 'amber';
          select coalesce(h->>'what', 'A number') || ' is ' || (h->>'found') || ' ' || (h->>'unit') || ': within our fallback, not our position of ' || (h->>'preferred')
            into v_reason from jsonb_array_elements(v_hits) h where h->>'grade' = 'amber' limit 1;
        elsif v_grade is null and jsonb_array_length(v_hits) > 0 then
          v_grade := 'green'; v_reason := 'Numbers within our position';
        elsif v_grade is null then
          v_grade := 'amber'; v_reason := 'Wording differs from ours';
        end if;
      end if;
    end if;
    v_items := v_items || jsonb_build_object('clause_id', k.id, 'title', k.title, 'grade', v_grade, 'reason', v_reason,
      'passage', v_passage, 'ours', k.ours, 'fallback', k.fallback, 'numbers', v_hits,
      'approver_id', k.approver_id, 'approver', k.approver,
      'can_fix', v_grade <> 'green' and k.ours is not null and length(k.ours) <= 20000);
  end loop;

  return jsonb_build_object('items', v_items,
    'counts', jsonb_build_object(
      'green', (select count(*) from jsonb_array_elements(v_items) e where e->>'grade' = 'green'),
      'amber', (select count(*) from jsonb_array_elements(v_items) e where e->>'grade' = 'amber'),
      'red', (select count(*) from jsonb_array_elements(v_items) e where e->>'grade' = 'red')),
    'open_fixes', (select coalesce(jsonb_agg(x.anchor), '[]'::jsonb) from docs.contract_comments x
      where x.contract_id = p_contract and x.kind = 'suggestion' and x.status = 'open' and x.source = 'team'));
end;
$$;

-- "Use our wording" / "Use our fallback": one tracked change replacing the clause's passage (or adding a missing clause
-- at the end). Worked out here from the current text, so nothing the browser sends ends up in the contract.
create or replace function revenue.contract_playbook_fix(p_tenant uuid, p_contract uuid, p_clause uuid, p_which text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  c revenue.contracts;
  it jsonb;
  v_new text;
  v_anchor text;
  v_at int;
  v_id uuid;
  v_tail int;
begin
  perform accounting.require_member(p_tenant);
  if p_which not in ('ours', 'fallback') then raise exception 'Choose our wording or our fallback'; end if;
  select * into c from revenue.contracts where id = p_contract and tenant_id = p_tenant;
  if not found then raise exception 'Contract not found'; end if;
  if c.status in ('terminated', 'expired') then raise exception 'This contract has ended'; end if;
  select e into it from jsonb_array_elements(revenue.contract_playbook_review(p_tenant, p_contract)->'items') e where (e->>'clause_id')::uuid = p_clause;
  if it is null then raise exception 'That clause isn''t in this review'; end if;
  v_new := nullif(btrim(it->>(case when p_which = 'ours' then 'ours' else 'fallback' end)), '');
  if v_new is null then raise exception 'The playbook has no % wording for this clause', case when p_which = 'ours' then 'standard' else 'fallback' end; end if;
  if length(v_new) > 20000 then raise exception 'That wording is too long to suggest as one change'; end if;

  if it->>'passage' is not null then
    v_anchor := it->>'passage';
    if length(v_anchor) > 20000 then raise exception 'That clause is too long to replace in one change'; end if;
    if v_anchor = v_new then raise exception 'The contract already has that wording'; end if;
    v_at := coalesce(docs.redline_locate(c.body, v_anchor, null), strpos(c.body, v_anchor) - 1);
  else
    -- Missing: add it after the last words of the text
    if coalesce(btrim(c.body), '') = '' then raise exception 'Write the contract first'; end if;
    v_tail := 40;
    loop
      v_anchor := right(rtrim(c.body, E' \t\r\n'), v_tail);
      exit when docs.redline_locate(c.body, v_anchor, null) is not null or v_tail >= length(c.body);
      v_tail := v_tail * 2;
    end loop;
    v_at := length(rtrim(c.body, E' \t\r\n')) - length(v_anchor);
    v_new := v_anchor || E'\n\n' || (it->>'title') || E'\n' || v_new;
  end if;
  if exists (select 1 from docs.contract_comments where contract_id = p_contract and kind = 'suggestion' and status = 'open'
             and anchor = v_anchor and suggestion = v_new) then
    raise exception 'That change is already suggested';
  end if;

  insert into docs.contract_comments (tenant_id, contract_id, share_id, kind, anchor, anchor_at, suggestion, body, author_kind, author_name, author_user, source)
  values (p_tenant, p_contract, null, 'suggestion', v_anchor, greatest(v_at, 0), v_new,
    'Playbook: ' || coalesce(it->>'reason', '') , 'internal',
    left('Playbook (' || coalesce((select coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), u.email) from auth.users u where u.id = auth.uid()), 'us') || ')', 200),
    auth.uid(), 'team')
  returning id into v_id;
  perform revenue.contract_event(p_contract, 'suggested', 'Playbook ' || case when p_which = 'ours' then 'wording' else 'fallback' end || ' suggested for ' || (it->>'title'));
  return v_id;
end;
$$;

-- Save one clause's number limits, match words, required flag and approver (owners and admins).
-- p_data: {limits: [{what, unit, better: lower|higher, preferred, fallback}], match_words, required, approver_id}
create or replace function revenue.save_clause_limits(p_tenant uuid, p_clause uuid, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  l jsonb;
  v_limits jsonb := '[]'::jsonb;
  v_approver uuid := nullif(p_data->>'approver_id', '')::uuid;
begin
  perform accounting.require_member(p_tenant);
  if coalesce(revenue.my_role(p_tenant), '') not in ('owner', 'admin') then raise exception 'Only an owner or admin can change the playbook'; end if;
  if not exists (select 1 from revenue.clauses where id = p_clause and tenant_id = p_tenant) then raise exception 'Clause not found'; end if;
  if jsonb_typeof(coalesce(p_data->'limits', '[]'::jsonb)) <> 'array' or jsonb_array_length(coalesce(p_data->'limits', '[]'::jsonb)) > 10 then
    raise exception 'Up to 10 number rules per clause';
  end if;
  for l in select * from jsonb_array_elements(coalesce(p_data->'limits', '[]'::jsonb)) loop
    if coalesce(l->>'unit', '') not in ('days', 'months', 'years', 'percent', 'times', 'amount') then raise exception 'Choose a unit for each number rule'; end if;
    if coalesce(l->>'better', 'lower') not in ('lower', 'higher') then raise exception 'Say whether lower or higher is better'; end if;
    if coalesce(l->>'preferred', '') !~ '^\d+(\.\d+)?$' then raise exception 'Give our position as a number'; end if;
    if coalesce(l->>'fallback', '') <> '' and (l->>'fallback') !~ '^\d+(\.\d+)?$' then raise exception 'Give the fallback as a number'; end if;
    if coalesce(l->>'fallback', '') <> '' and ((coalesce(l->>'better', 'lower') = 'lower' and (l->>'fallback')::numeric < (l->>'preferred')::numeric)
        or (l->>'better' = 'higher' and (l->>'fallback')::numeric > (l->>'preferred')::numeric)) then
      raise exception 'The fallback should be further from what we want than our position';
    end if;
    v_limits := v_limits || jsonb_strip_nulls(jsonb_build_object('what', left(nullif(btrim(coalesce(l->>'what', '')), ''), 80), 'unit', l->>'unit',
      'better', coalesce(l->>'better', 'lower'), 'preferred', (l->>'preferred')::numeric,
      'fallback', case when coalesce(l->>'fallback', '') <> '' then (l->>'fallback')::numeric end));
  end loop;
  if v_approver is not null and not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = v_approver) then
    raise exception 'The approver must be on the team';
  end if;
  insert into revenue.clause_playbooks (clause_id, tenant_id, limits, match_words, required, approver_id, updated_by, updated_at)
  values (p_clause, p_tenant, v_limits, nullif(btrim(left(coalesce(p_data->>'match_words', ''), 500)), ''),
    coalesce((p_data->>'required')::boolean, false), v_approver, auth.uid(), now())
  on conflict (clause_id) do update set limits = excluded.limits, match_words = excluded.match_words, required = excluded.required,
    approver_id = excluded.approver_id, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  return jsonb_build_object('limits', v_limits, 'required', coalesce((p_data->>'required')::boolean, false), 'approver_id', v_approver);
end;
$$;

-- When a contract goes for approval, each red clause's named approver joins the end of that approval round.
create or replace function revenue.contracts_playbook_approver()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_round int;
  v_pos int;
  it jsonb;
  v_added text[] := '{}';
begin
  if new.status <> 'in_review' or old.status = 'in_review' then return null; end if;
  begin
    select max(round) into v_round from revenue.contract_approvals where contract_id = new.id;
    if v_round is null then return null; end if;
    for it in
      select e from jsonb_array_elements(revenue.contract_playbook_review(new.tenant_id, new.id)->'items') e
      where e->>'grade' = 'red' and e->>'approver_id' is not null
    loop
      if exists (select 1 from revenue.contract_approvals where contract_id = new.id and round = v_round and approver_id = (it->>'approver_id')::uuid) then continue; end if;
      select coalesce(max(position), 0) + 1 into v_pos from revenue.contract_approvals where contract_id = new.id and round = v_round;
      insert into revenue.contract_approvals (tenant_id, contract_id, round, position, approver_id, status, note)
      values (new.tenant_id, new.id, v_round, v_pos, (it->>'approver_id')::uuid, 'waiting', 'Added by the playbook: ' || (it->>'title') || ' is red');
      v_added := v_added || (it->>'title');
    end loop;
    if cardinality(v_added) > 0 then
      perform revenue.contract_event(new.id, 'playbook_approver', 'Playbook added an approver for ' || array_to_string(v_added, ', '));
    end if;
  exception when others then
    -- Never block sending for approval because of the playbook check
    raise warning 'playbook approver check failed for %: %', new.id, sqlerrm;
  end;
  return null;
end;
$$;

drop trigger if exists contracts_playbook_approver on revenue.contracts;
create trigger contracts_playbook_approver after update of status on revenue.contracts
  for each row execute function revenue.contracts_playbook_approver();

revoke all on function revenue.playbook_numbers(text, text), revenue.playbook_passage(text, text, text), revenue.contracts_playbook_approver()
  from public, anon, authenticated;
revoke all on function revenue.contract_playbook_review(uuid, uuid), revenue.contract_playbook_fix(uuid, uuid, uuid, text),
  revenue.save_clause_limits(uuid, uuid, jsonb) from public, anon;
grant execute on function revenue.contract_playbook_review(uuid, uuid), revenue.contract_playbook_fix(uuid, uuid, uuid, text),
  revenue.save_clause_limits(uuid, uuid, jsonb) to authenticated;

-- clause_playbook (1598) now also returns the new fields
create or replace function revenue.clause_playbook(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform revenue.require_reader(p_tenant);
  return coalesce((select json_object_agg(p.clause_id, json_build_object(
      'fallback', p.fallback, 'red_lines', p.red_lines, 'needs_approval', p.needs_approval, 'updated_at', p.updated_at,
      'limits', p.limits, 'match_words', p.match_words, 'required', p.required, 'approver_id', p.approver_id,
      'updated_by', (select coalesce(u.raw_user_meta_data->>'full_name', u.email) from auth.users u where u.id = p.updated_by)))
    from revenue.clause_playbooks p where p.tenant_id = p_tenant), '{}'::json);
end;
$$;

-- 1598's save: clearing the wording no longer deletes number rules, match words or the approver
create or replace function revenue.save_clause_playbook(p_tenant uuid, p_clause uuid, p_data jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_fallback text := nullif(btrim(coalesce(p_data->>'fallback', '')), '');
  v_red text := nullif(btrim(coalesce(p_data->>'red_lines', '')), '');
  v_approval boolean := coalesce((p_data->>'needs_approval')::boolean, false);
begin
  perform accounting.require_member(p_tenant);
  if coalesce(revenue.my_role(p_tenant), '') not in ('owner', 'admin') then
    raise exception 'Only an owner or admin can change the playbook';
  end if;
  if not exists (select 1 from revenue.clauses where id = p_clause and tenant_id = p_tenant) then
    raise exception 'Clause not found';
  end if;
  if length(v_fallback) > 20000 then raise exception 'Keep the fallback wording under 20,000 characters'; end if;
  if length(v_red) > 5000 then raise exception 'Keep the red lines under 5,000 characters'; end if;
  if v_fallback is null and v_red is null and not v_approval then
    delete from revenue.clause_playbooks where clause_id = p_clause and tenant_id = p_tenant
      and limits = '[]'::jsonb and match_words is null and not required and approver_id is null;
    update revenue.clause_playbooks set fallback = null, red_lines = null, needs_approval = false, updated_by = auth.uid(), updated_at = now()
      where clause_id = p_clause and tenant_id = p_tenant;
    return null;
  end if;
  insert into revenue.clause_playbooks (clause_id, tenant_id, fallback, red_lines, needs_approval, updated_by, updated_at)
  values (p_clause, p_tenant, v_fallback, v_red, v_approval, auth.uid(), now())
  on conflict (clause_id) do update set fallback = excluded.fallback, red_lines = excluded.red_lines,
    needs_approval = excluded.needs_approval, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  return json_build_object('fallback', v_fallback, 'red_lines', v_red, 'needs_approval', v_approval);
end;
$$;

notify pgrst, 'reload schema';
