-- 8352 SOX deficiencies and remediation.
--
-- The control library and testing exist (grc.controls, compliance tests). Missing: what happens when a control fails.
--   grc.deficiencies        one row per control weakness: what went wrong, which control, how likely and how big the
--                           possible misstatement is, whether a compensating control covers it, owner, target date.
--   grc.remediation_steps   the fix plan, step by step; a deficiency can only be closed once every step is done and a
--                           retest has passed.
--   grc.df8352_list / df8352_save / df8352_step / df8352_close / df8352_delete
-- Severity is rule-based (no AI) with a Why? line, following the usual SOX 404 ladder:
--   material weakness       likelihood 'reasonably possible' or 'probable' AND impact 'material', with no compensating control
--   significant deficiency  impact 'material' but compensated, OR likelihood 'probable' with impact 'more than minor'
--   deficiency              everything else
-- Read: any member. Change: owner, admin, accountant. Needs 8350.

create table if not exists grc.deficiencies (
  id              uuid primary key default gen_random_uuid(),
  tenant_id       uuid not null references public.tenants(id) on delete cascade,
  ref             int not null,
  title           text not null check (length(btrim(title)) between 1 and 200),
  description     text not null default '' check (length(description) <= 4000),
  control_id      uuid references grc.controls(id) on delete set null,
  found_on        date not null default current_date,
  found_by        text not null default 'internal test' check (length(found_by) <= 100),
  likelihood      text not null default 'remote' check (likelihood in ('remote', 'reasonably_possible', 'probable')),
  impact          text not null default 'minor' check (impact in ('minor', 'more_than_minor', 'material')),
  compensated     boolean not null default false,
  owner_id        uuid references auth.users(id) on delete set null,
  target_date     date,
  status          text not null default 'open' check (status in ('open', 'remediating', 'retest', 'closed')),
  retest_passed_on date,
  closed_on       date,
  closing_note    text not null default '' check (length(closing_note) <= 2000),
  created_at      timestamptz not null default now(),
  created_by      uuid default auth.uid(),
  updated_at      timestamptz not null default now(),
  unique (tenant_id, ref)
);
create table if not exists grc.remediation_steps (
  id             uuid primary key default gen_random_uuid(),
  tenant_id      uuid not null references public.tenants(id) on delete cascade,
  deficiency_id  uuid not null references grc.deficiencies(id) on delete cascade,
  step           text not null check (length(btrim(step)) between 1 and 500),
  due_on         date,
  done_on        date,
  created_at     timestamptz not null default now()
);
create index if not exists remediation_steps_def_idx on grc.remediation_steps (tenant_id, deficiency_id);

alter table grc.deficiencies enable row level security;
alter table grc.remediation_steps enable row level security;
revoke all on grc.deficiencies, grc.remediation_steps from public, anon;
grant select on grc.deficiencies, grc.remediation_steps to authenticated;
drop policy if exists deficiencies_member_read on grc.deficiencies;
create policy deficiencies_member_read on grc.deficiencies for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = deficiencies.tenant_id and m.user_id = (select auth.uid())));
drop policy if exists remediation_steps_member_read on grc.remediation_steps;
create policy remediation_steps_member_read on grc.remediation_steps for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = remediation_steps.tenant_id and m.user_id = (select auth.uid())));

create or replace function grc.df8352_severity(p_likelihood text, p_impact text, p_compensated boolean)
returns jsonb language sql immutable set search_path to '' as $$
  select case
    when p_impact = 'material' and p_likelihood in ('reasonably_possible', 'probable') and not p_compensated then
      jsonb_build_object('level', 'material_weakness', 'why', 'A material misstatement is ' || replace(p_likelihood, '_', ' ')
        || ' and no other control would catch it. This must be disclosed in a SOX 404 report.')
    when p_impact = 'material' and p_compensated then
      jsonb_build_object('level', 'significant', 'why', 'The possible error is material, but a compensating control lowers the risk.')
    when p_impact = 'material' then
      jsonb_build_object('level', 'significant', 'why', 'The possible error is material, though only remotely likely.')
    when p_likelihood = 'probable' and p_impact = 'more_than_minor' then
      jsonb_build_object('level', 'significant', 'why', 'An error larger than minor is probable. Tell the audit committee.')
    else jsonb_build_object('level', 'deficiency', 'why', 'Likelihood ' || replace(p_likelihood, '_', ' ') || ' and impact '
      || replace(p_impact, '_', ' ') || ': a control deficiency to fix, not reportable on its own.')
  end
$$;

create or replace function grc.df8352_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform grc.cg8350_role(p_tenant, false);
  return jsonb_build_object(
    'people', grc.cg8350_people(p_tenant),
    'controls', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'title', c.title) order by c.title), '[]') from grc.controls c where c.tenant_id = p_tenant),
    'deficiencies', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', d.id, 'ref', d.ref, 'title', d.title, 'description', d.description, 'control_id', d.control_id, 'control', c.title,
        'found_on', d.found_on, 'found_by', d.found_by, 'likelihood', d.likelihood, 'impact', d.impact, 'compensated', d.compensated,
        'owner_id', d.owner_id, 'owner', coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email),
        'target_date', d.target_date, 'status', d.status, 'retest_passed_on', d.retest_passed_on, 'closed_on', d.closed_on,
        'closing_note', d.closing_note, 'severity', grc.df8352_severity(d.likelihood, d.impact, d.compensated),
        'overdue', d.status <> 'closed' and d.target_date < current_date,
        'steps', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'step', s.step, 'due_on', s.due_on, 'done_on', s.done_on)
                   order by s.created_at), '[]') from grc.remediation_steps s where s.deficiency_id = d.id))
      order by d.status = 'closed', d.ref desc), '[]')
      from grc.deficiencies d left join grc.controls c on c.id = d.control_id left join auth.users u on u.id = d.owner_id
      where d.tenant_id = p_tenant));
end $$;

create or replace function grc.df8352_save(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid; v_owner uuid := nullif(p_data->>'owner_id', '')::uuid; v_control uuid := nullif(p_data->>'control_id', '')::uuid;
begin
  perform grc.cg8350_role(p_tenant, true);
  if v_owner is not null and not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = v_owner) then
    raise exception 'The owner must be a member of this company';
  end if;
  if v_control is not null and not exists (select 1 from grc.controls c where c.id = v_control and c.tenant_id = p_tenant) then
    raise exception 'That control was not found';
  end if;
  if p_id is null then
    perform pg_advisory_xact_lock(hashtext('grc.deficiencies:' || p_tenant::text));
    insert into grc.deficiencies (tenant_id, ref, title, description, control_id, found_on, found_by, likelihood, impact, compensated, owner_id, target_date)
    values (p_tenant, coalesce((select max(ref) from grc.deficiencies where tenant_id = p_tenant), 0) + 1,
            btrim(p_data->>'title'), coalesce(p_data->>'description', ''), v_control,
            coalesce(nullif(p_data->>'found_on', '')::date, current_date), coalesce(nullif(p_data->>'found_by', ''), 'internal test'),
            coalesce(p_data->>'likelihood', 'remote'), coalesce(p_data->>'impact', 'minor'), coalesce((p_data->>'compensated')::boolean, false),
            v_owner, nullif(p_data->>'target_date', '')::date)
    returning id into v_id;
  else
    update grc.deficiencies set title = btrim(p_data->>'title'), description = coalesce(p_data->>'description', ''), control_id = v_control,
           found_on = coalesce(nullif(p_data->>'found_on', '')::date, found_on), found_by = coalesce(nullif(p_data->>'found_by', ''), found_by),
           likelihood = coalesce(p_data->>'likelihood', likelihood), impact = coalesce(p_data->>'impact', impact),
           compensated = coalesce((p_data->>'compensated')::boolean, compensated), owner_id = v_owner,
           target_date = nullif(p_data->>'target_date', '')::date, updated_at = now()
     where id = p_id and tenant_id = p_tenant and status <> 'closed' returning id into v_id;
    if v_id is null then raise exception 'Deficiency not found or already closed'; end if;
  end if;
  return v_id;
end $$;

-- p_action: 'add' (p_text, p_due), 'done', 'undo', 'remove' (p_step)
create or replace function grc.df8352_step(p_tenant uuid, p_deficiency uuid, p_action text, p_step uuid, p_text text, p_due date)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform grc.cg8350_role(p_tenant, true);
  if not exists (select 1 from grc.deficiencies d where d.id = p_deficiency and d.tenant_id = p_tenant and d.status <> 'closed') then
    raise exception 'Deficiency not found or already closed';
  end if;
  if p_action = 'add' then
    insert into grc.remediation_steps (tenant_id, deficiency_id, step, due_on) values (p_tenant, p_deficiency, btrim(p_text), p_due);
    update grc.deficiencies set status = 'remediating', updated_at = now() where id = p_deficiency and status = 'open';
  elsif p_action in ('done', 'undo', 'remove') then
    if not exists (select 1 from grc.remediation_steps s where s.id = p_step and s.deficiency_id = p_deficiency and s.tenant_id = p_tenant) then
      raise exception 'Step not found';
    end if;
    if p_action = 'remove' then delete from grc.remediation_steps where id = p_step;
    else update grc.remediation_steps set done_on = case when p_action = 'done' then current_date end where id = p_step; end if;
    -- all steps done moves it to retest; reopening a step moves it back
    update grc.deficiencies d set status = case
        when exists (select 1 from grc.remediation_steps s where s.deficiency_id = d.id)
         and not exists (select 1 from grc.remediation_steps s where s.deficiency_id = d.id and s.done_on is null) then 'retest'
        when exists (select 1 from grc.remediation_steps s where s.deficiency_id = d.id) then 'remediating' else 'open' end,
      updated_at = now() where d.id = p_deficiency;
  else
    raise exception 'Unknown step action';
  end if;
end $$;

-- Close after a passed retest. Every step must be done.
create or replace function grc.df8352_close(p_tenant uuid, p_id uuid, p_retest_on date, p_note text)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform grc.cg8350_role(p_tenant, true);
  if not exists (select 1 from grc.deficiencies d where d.id = p_id and d.tenant_id = p_tenant and d.status = 'retest') then
    raise exception 'Finish every fix step before closing';
  end if;
  if length(btrim(coalesce(p_note, ''))) < 5 then raise exception 'Say how the retest showed the control now works'; end if;
  update grc.deficiencies set status = 'closed', retest_passed_on = coalesce(p_retest_on, current_date), closed_on = current_date,
         closing_note = btrim(p_note), updated_at = now() where id = p_id;
end $$;

create or replace function grc.df8352_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform grc.cg8350_role(p_tenant, true);
  if exists (select 1 from grc.deficiencies where id = p_id and tenant_id = p_tenant and status = 'closed') then
    raise exception 'Closed deficiencies are kept as an audit record';
  end if;
  delete from grc.deficiencies where id = p_id and tenant_id = p_tenant;
end $$;

revoke all on function grc.df8352_severity(text, text, boolean) from public, anon, authenticated;
revoke all on function grc.df8352_list(uuid), grc.df8352_save(uuid, uuid, jsonb), grc.df8352_step(uuid, uuid, text, uuid, text, date),
  grc.df8352_close(uuid, uuid, date, text), grc.df8352_delete(uuid, uuid) from public, anon;
grant execute on function grc.df8352_list(uuid), grc.df8352_save(uuid, uuid, jsonb), grc.df8352_step(uuid, uuid, text, uuid, text, date),
  grc.df8352_close(uuid, uuid, date, text), grc.df8352_delete(uuid, uuid) to authenticated;
