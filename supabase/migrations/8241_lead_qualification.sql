-- 8241 Lead qualification checklist (budget, decision maker, need, timing).
--
-- A lead is scored by crm.score_rules (017) and routed by territories; neither says whether a person has actually checked the
-- lead is worth chasing. This adds a four-question check per lead, answered yes / no / not sure, with an optional note each:
--   budget     they have money set aside for this
--   authority  we are talking to the person who decides (or they have brought them in)
--   need       they have a real problem we solve
--   timing     they want to buy within the next 3 months
-- Verdict (rules, shown with its why):
--   qualified       need is yes and at least 3 of the 4 are yes            -> suggest converting to a deal
--   not_a_fit       need is no, or 2 or more are no                         -> suggest disqualifying
--   keep_working    anything else, with the questions still open listed
--   not_checked     no answers yet
-- Saving an answer on a 'new' lead moves it to 'working'. Converting and disqualifying stay on the existing lead screen.
-- Any company member except viewers can answer; every member can read. Undo: supabase/rollback/8241_lead_qualification_down.sql

create table if not exists crm.lead_qualification (
  lead_id uuid primary key references crm.leads(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  budget text not null default 'unknown' check (budget in ('yes', 'no', 'unknown')),
  authority text not null default 'unknown' check (authority in ('yes', 'no', 'unknown')),
  need text not null default 'unknown' check (need in ('yes', 'no', 'unknown')),
  timing text not null default 'unknown' check (timing in ('yes', 'no', 'unknown')),
  notes jsonb not null default '{}'::jsonb,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);
create index if not exists lead_qualification_tenant on crm.lead_qualification (tenant_id);
alter table crm.lead_qualification enable row level security;
revoke all on crm.lead_qualification from public, anon, authenticated;
grant select on crm.lead_qualification to authenticated;
drop policy if exists tenant_rows on crm.lead_qualification;
create policy tenant_rows on crm.lead_qualification for select to authenticated
  using (tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = (select auth.uid())));

create or replace function crm.lq8241_verdict(p_budget text, p_authority text, p_need text, p_timing text)
returns jsonb language sql immutable set search_path to '' as $$
  with a as (select (p_budget = 'yes')::int + (p_authority = 'yes')::int + (p_need = 'yes')::int + (p_timing = 'yes')::int yes,
                    (p_budget = 'no')::int + (p_authority = 'no')::int + (p_need = 'no')::int + (p_timing = 'no')::int no)
  select case
    when a.yes + a.no = 0 then jsonb_build_object('verdict', 'not_checked', 'why', 'No questions answered yet.')
    when p_need = 'no' then jsonb_build_object('verdict', 'not_a_fit', 'why', 'They do not have a problem we solve.')
    when a.no >= 2 then jsonb_build_object('verdict', 'not_a_fit', 'why', a.no || ' of the 4 questions are a no.')
    when p_need = 'yes' and a.yes >= 3 then jsonb_build_object('verdict', 'qualified',
      'why', 'They have a real need and ' || a.yes || ' of the 4 questions are a yes. Turn this lead into a deal.')
    else jsonb_build_object('verdict', 'keep_working', 'why', a.yes || ' yes, ' || a.no || ' no, ' || (4 - a.yes - a.no)
      || ' not sure yet' || case when p_need <> 'yes' then '. Confirm they have a real need first.' else '.' end)
  end from a
$$;

-- Open leads (new or working) with their answers and verdict.
create or replace function crm.lead_qualification_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()) then
    raise exception 'Not a member of this company' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'can_write', exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid() and m.role <> 'viewer'),
    'leads', coalesce((select jsonb_agg(jsonb_build_object(
        'id', l.id, 'name', l.name, 'company_name', l.company_name, 'source', l.source, 'status', l.status, 'score', l.score,
        'owner_email', u.email, 'created_at', l.created_at,
        'budget', coalesce(q.budget, 'unknown'), 'authority', coalesce(q.authority, 'unknown'),
        'need', coalesce(q.need, 'unknown'), 'timing', coalesce(q.timing, 'unknown'),
        'notes', coalesce(q.notes, '{}'::jsonb), 'checked_at', q.updated_at)
        || crm.lq8241_verdict(coalesce(q.budget, 'unknown'), coalesce(q.authority, 'unknown'), coalesce(q.need, 'unknown'), coalesce(q.timing, 'unknown'))
        order by l.score desc, l.created_at desc)
      from (select * from crm.leads x where x.tenant_id = p_tenant and x.status in ('new', 'working')
             order by x.score desc, x.created_at desc limit 500) l
      left join crm.lead_qualification q on q.lead_id = l.id
      left join auth.users u on u.id = l.owner_id), '[]'::jsonb));
end $$;

create or replace function crm.lead_qualification_save(p_tenant uuid, p_lead uuid, p_budget text, p_authority text,
                                                        p_need text, p_timing text, p_notes jsonb default '{}'::jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_notes jsonb := '{}'::jsonb; k text;
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid() and m.role <> 'viewer') then
    raise exception 'You cannot change leads in this company' using errcode = '42501';
  end if;
  if not exists (select 1 from crm.leads l where l.id = p_lead and l.tenant_id = p_tenant) then
    raise exception 'Lead not found';
  end if;
  if coalesce(p_budget, '') not in ('yes', 'no', 'unknown') or coalesce(p_authority, '') not in ('yes', 'no', 'unknown')
     or coalesce(p_need, '') not in ('yes', 'no', 'unknown') or coalesce(p_timing, '') not in ('yes', 'no', 'unknown') then
    raise exception 'Each answer must be yes, no or not sure';
  end if;
  -- Keep only the four known notes, trimmed to 500 characters each.
  if jsonb_typeof(p_notes) = 'object' then
    foreach k in array array['budget', 'authority', 'need', 'timing'] loop
      if nullif(btrim(p_notes ->> k), '') is not null then
        v_notes := v_notes || jsonb_build_object(k, left(btrim(p_notes ->> k), 500));
      end if;
    end loop;
  end if;
  insert into crm.lead_qualification (lead_id, tenant_id, budget, authority, need, timing, notes, updated_by, updated_at)
    values (p_lead, p_tenant, p_budget, p_authority, p_need, p_timing, v_notes, auth.uid(), now())
  on conflict (lead_id) do update set budget = excluded.budget, authority = excluded.authority, need = excluded.need,
    timing = excluded.timing, notes = excluded.notes, updated_by = excluded.updated_by, updated_at = now();
  update crm.leads set status = 'working', updated_at = now() where id = p_lead and tenant_id = p_tenant and status = 'new';
  return crm.lq8241_verdict(p_budget, p_authority, p_need, p_timing);
end $$;

revoke all on function crm.lq8241_verdict(text, text, text, text) from public, anon;
revoke all on function crm.lead_qualification_list(uuid), crm.lead_qualification_save(uuid, uuid, text, text, text, text, jsonb) from public, anon;
grant execute on function crm.lq8241_verdict(text, text, text, text) to authenticated;
grant execute on function crm.lead_qualification_list(uuid), crm.lead_qualification_save(uuid, uuid, text, text, text, text, jsonb) to authenticated;
