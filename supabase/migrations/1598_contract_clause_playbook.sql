-- 1598: Clause playbook and clause check for contracts.
-- For each clause in the library, a company can note the wording it will accept instead (fallback),
-- what it never accepts (red lines) and whether a change needs an owner or admin to look at it.
-- On a contract made from a template, the clause check compares the contract text with the standard
-- clauses and says, clause by clause: standard, fallback used, details differ, changed or missing.
-- Plain text comparison only, no AI.
-- Rebuilt from the Nov 26 "godmode contracts" idea (negotiation playbooks, counter proposals) on the
-- existing revenue.contracts / revenue.clauses tables. The draft made a second contracts schema,
-- scored with random() and was never applied.
-- Additive only: one new table and new functions. Undo: supabase/rollback/1598_contract_clause_playbook_down.sql

create table if not exists revenue.clause_playbooks (
  clause_id uuid primary key references revenue.clauses(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  fallback text check (fallback is null or length(fallback) <= 20000),
  red_lines text check (red_lines is null or length(red_lines) <= 5000),
  needs_approval boolean not null default false,
  updated_by uuid,
  updated_at timestamptz not null default now()
);
create index if not exists clause_playbooks_tenant_idx on revenue.clause_playbooks (tenant_id);

-- Read and written only through the functions below.
alter table revenue.clause_playbooks enable row level security;
revoke all on revenue.clause_playbooks from public, anon, authenticated;

-- Text compared without case, extra spaces or curly quotes getting in the way.
create or replace function revenue.clause_text_norm(p_text text)
returns text language sql immutable set search_path to '' as $$
  select lower(btrim(regexp_replace(translate(coalesce(p_text, ''), '‘’“”', '''''""'), '\s+', ' ', 'g')));
$$;

-- True when the (normalised) contract text contains p_source. Any {{name}} still in p_source matches
-- whatever was written in its place. Null if the text can't be compared.
create or replace function revenue.clause_text_matches(p_norm_body text, p_source text)
returns boolean language plpgsql immutable set search_path to '' as $$
declare
  pattern text := revenue.clause_text_norm(p_source);
begin
  if pattern = '' then return false; end if;
  pattern := regexp_replace(pattern, '\{\{ ?[a-z0-9_]+ ?\}\}', chr(1), 'g');
  pattern := regexp_replace(pattern, '([].^$*+?(){}|\\[])', '\\\1', 'g');
  pattern := replace(pattern, chr(1), '.+?');
  return p_norm_body ~ pattern;
exception when others then
  return null;
end;
$$;

-- The text under a numbered heading such as "7. Limitation of liability", up to the next numbered heading.
create or replace function revenue.clause_section(p_body text, p_title text)
returns text language plpgsql immutable set search_path to '' as $$
declare
  m text[];
begin
  m := regexp_match(coalesce(p_body, ''),
    '(^|\n)[ \t]*[0-9]+\.[ \t]*' || regexp_replace(btrim(p_title), '([].^$*+?(){}|\\[])', '\\\1', 'g') || '[ \t]*\r?\n(.*)$', 'i');
  if m is null then return null; end if;
  return nullif(btrim(regexp_replace(m[2], '\n[ \t]*[0-9]+\.[ \t]+\S.*$', ''), E' \t\r\n'), '');
exception when others then
  return null;
end;
$$;

-- Every playbook entry for the company, keyed by clause id.
create or replace function revenue.clause_playbook(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform revenue.require_reader(p_tenant);
  return coalesce((select json_object_agg(p.clause_id, json_build_object(
      'fallback', p.fallback, 'red_lines', p.red_lines, 'needs_approval', p.needs_approval, 'updated_at', p.updated_at,
      'updated_by', (select coalesce(u.raw_user_meta_data->>'full_name', u.email) from auth.users u where u.id = p.updated_by)))
    from revenue.clause_playbooks p where p.tenant_id = p_tenant), '{}'::json);
end;
$$;

-- Save one clause's playbook. Owners and admins only. Leaving everything blank removes it.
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
    delete from revenue.clause_playbooks where clause_id = p_clause and tenant_id = p_tenant;
    return null;
  end if;
  insert into revenue.clause_playbooks (clause_id, tenant_id, fallback, red_lines, needs_approval, updated_by, updated_at)
  values (p_clause, p_tenant, v_fallback, v_red, v_approval, auth.uid(), now())
  on conflict (clause_id) do update set fallback = excluded.fallback, red_lines = excluded.red_lines,
    needs_approval = excluded.needs_approval, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  return json_build_object('fallback', v_fallback, 'red_lines', v_red, 'needs_approval', v_approval);
end;
$$;

-- Clause by clause, how a contract's text compares with its template's standard clauses.
--   standard   the standard wording with this contract's details is in the text
--   fallback   the playbook's fallback wording is in the text
--   details    the standard wording is there, but a filled-in date, name or amount differs from the contract details
--   changed    the clause heading is there but the wording was changed
--   missing    neither the wording nor the heading was found
create or replace function revenue.contract_clause_check(p_tenant uuid, p_contract uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  c revenue.contracts;
  t revenue.contract_templates;
  v_vars jsonb;
  v_norm text;
  v_items json;
begin
  perform revenue.require_reader(p_tenant);
  select * into c from revenue.contracts where id = p_contract and tenant_id = p_tenant;
  if not found then raise exception 'Contract not found'; end if;
  select * into t from revenue.contract_templates where id = c.template_id and tenant_id = p_tenant;
  if not found then
    return json_build_object('template', null, 'clauses', '[]'::json, 'counts', '{}'::json, 'attention', 0);
  end if;

  -- The same values the template was filled with when the contract was made, from the contract as it is now.
  v_vars := coalesce(c.variables, '{}'::jsonb) || revenue.standard_vars(p_tenant, jsonb_build_object(
    'counterparty', c.counterparty, 'start_date', c.start_date, 'end_date', c.end_date, 'value', c.value,
    'currency', c.currency, 'notice_days', c.notice_days, 'renewal_months', c.renewal_months));
  v_norm := revenue.clause_text_norm(c.body);

  with clauses as (
    select x.n, cl.id, cl.title, cl.category, cl.body as raw, revenue.fill(cl.body, v_vars) as expected,
      p.fallback, p.red_lines, coalesce(p.needs_approval, false) as needs_approval
    from unnest(t.clause_ids) with ordinality as x(id, n)
    join revenue.clauses cl on cl.id = x.id and cl.tenant_id = p_tenant
    left join revenue.clause_playbooks p on p.clause_id = cl.id and p.tenant_id = p_tenant
  ), checked as (
    select k.*,
      case
        when revenue.clause_text_matches(v_norm, k.expected) then 'standard'
        when k.fallback is not null and revenue.clause_text_matches(v_norm, revenue.fill(k.fallback, v_vars)) then 'fallback'
        when revenue.clause_text_matches(v_norm, k.raw) then 'details'
        when revenue.clause_section(c.body, k.title) is not null then 'changed'
        else 'missing'
      end as status
    from clauses k
  )
  select json_agg(json_build_object(
      'n', ch.n, 'clause_id', ch.id, 'title', ch.title, 'category', ch.category, 'status', ch.status,
      'standard', ch.expected,
      'current', case when ch.status in ('changed', 'details') then revenue.clause_section(c.body, ch.title) end,
      'fallback', ch.fallback, 'red_lines', ch.red_lines, 'needs_approval', ch.needs_approval,
      'attention', ch.needs_approval and ch.status in ('changed', 'missing'))
    order by ch.n)
  into v_items from checked ch;

  return json_build_object(
    'template', t.name,
    'clauses', coalesce(v_items, '[]'::json),
    'counts', coalesce((select json_object_agg(s, n) from (
      select e->>'status' as s, count(*) as n from json_array_elements(coalesce(v_items, '[]'::json)) e group by 1) z), '{}'::json),
    'attention', (select count(*) from json_array_elements(coalesce(v_items, '[]'::json)) e where (e->>'attention')::boolean));
end;
$$;

revoke all on function revenue.clause_text_norm(text), revenue.clause_text_matches(text, text), revenue.clause_section(text, text)
  from public, anon, authenticated;
revoke all on function revenue.clause_playbook(uuid), revenue.save_clause_playbook(uuid, uuid, jsonb), revenue.contract_clause_check(uuid, uuid)
  from public, anon;
grant execute on function revenue.clause_playbook(uuid), revenue.save_clause_playbook(uuid, uuid, jsonb), revenue.contract_clause_check(uuid, uuid)
  to authenticated;

notify pgrst, 'reload schema';
