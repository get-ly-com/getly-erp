-- 8362 Audit report (Audit Management gap).
--
-- Builds the report for one audit from its fieldwork (8361) and the plan item tied to it (8360): what was tested, what
-- failed, and an overall rating worked out by rule, with the reasons. The writer adds a summary and can override the
-- rating with a reason. Issuing freezes a copy, so later fieldwork edits do not change an issued report.
--
--   rating   not_enough_work      no steps, or under 80% of steps finished
--            major_improvement    a high-risk step has exceptions, or 10%+ of tested items failed
--            some_improvement     any exceptions
--            satisfactory         otherwise
--
-- Access through grc.am8360_access (8360). Writes go through the functions only. Rules only, no AI.

create table if not exists grc.am8362_reports (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  audit_id uuid not null,
  title text not null default '',
  summary text not null default '',
  rating_override text check (rating_override in ('satisfactory', 'some_improvement', 'major_improvement')),
  override_reason text not null default '',
  status text not null default 'draft' check (status in ('draft', 'issued')),
  issued_at timestamptz,
  issued_by uuid,
  snapshot jsonb,
  updated_at timestamptz not null default now(),
  unique (tenant_id, audit_id)
);

alter table grc.am8362_reports enable row level security;
drop policy if exists am8362_reports_read on grc.am8362_reports;
create policy am8362_reports_read on grc.am8362_reports for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = am8362_reports.tenant_id and m.user_id = auth.uid()));
revoke all on grc.am8362_reports from anon, public;
grant select on grc.am8362_reports to authenticated;

-- The live figures and rating. No access check (callers do it).
create or replace function grc.am8362_build(p_tenant uuid, p_audit uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_steps int; v_done int; v_exc int; v_tested int; v_failed int; v_high_exc int; v_rating text; v_why text[] := '{}';
        v_areas jsonb; v_issues jsonb; v_plan jsonb;
begin
  select count(*), count(*) filter (where r.result in ('passed', 'exceptions', 'not_applicable')),
         count(*) filter (where r.result = 'exceptions'), coalesce(sum(r.tested), 0), coalesce(sum(r.exceptions), 0),
         count(*) filter (where r.result = 'exceptions' and r.risk = 'high')
    into v_steps, v_done, v_exc, v_tested, v_failed, v_high_exc
    from grc.am8361_rows(p_tenant, p_audit) r;

  if v_steps = 0 then
    v_rating := 'not_enough_work'; v_why := v_why || 'No test steps recorded yet'::text;
  elsif v_done * 100 < v_steps * 80 then
    v_rating := 'not_enough_work'; v_why := v_why || format('Only %s of %s steps finished (80%% needed)', v_done, v_steps);
  elsif v_high_exc > 0 then
    v_rating := 'major_improvement'; v_why := v_why || format('%s high-risk step(s) found failures', v_high_exc);
  elsif v_tested > 0 and v_failed * 10 >= v_tested then
    v_rating := 'major_improvement'; v_why := v_why || format('%s of %s items tested failed (10%% or more)', v_failed, v_tested);
  elsif v_exc > 0 then
    v_rating := 'some_improvement'; v_why := v_why || format('%s step(s) found failures, none high-risk, under 10%% of items', v_exc);
  else
    v_rating := 'satisfactory'; v_why := v_why || format('All %s finished steps passed', v_done);
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('area', a.area, 'steps', a.n, 'passed', a.p, 'exceptions', a.e, 'tested', a.t, 'failed', a.f)
                            order by a.area), '[]'::jsonb) into v_areas
    from (select coalesce(nullif(r.area, ''), 'General') area, count(*) n, count(*) filter (where r.result = 'passed') p,
                 count(*) filter (where r.result = 'exceptions') e, sum(r.tested) t, sum(r.exceptions) f
            from grc.am8361_rows(p_tenant, p_audit) r group by 1) a;

  select coalesce(jsonb_agg(jsonb_build_object('area', r.area, 'step', r.step, 'risk', r.risk, 'tested', r.tested,
                            'failed', r.exceptions, 'note', r.note) order by (r.risk = 'high') desc, r.exceptions desc), '[]'::jsonb)
    into v_issues from grc.am8361_rows(p_tenant, p_audit) r where r.result = 'exceptions';

  select jsonb_build_object('area', i.area, 'year', i.plan_year, 'owner_name', i.owner_name) into v_plan
    from grc.am8360_plan_items i where i.tenant_id = p_tenant and i.audit_id = p_audit order by i.plan_year desc limit 1;

  return jsonb_build_object('totals', jsonb_build_object('steps', v_steps, 'done', v_done, 'exceptions', v_exc,
           'items_tested', v_tested, 'items_failed', v_failed),
         'rating', v_rating, 'why', to_jsonb(v_why), 'areas', v_areas, 'issues', v_issues, 'plan', v_plan, 'built_at', now());
end $$;

create or replace function grc.am_report(p_tenant uuid, p_audit uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text; r grc.am8362_reports;
begin
  v_role := grc.am8360_access(p_tenant);
  select * into r from grc.am8362_reports x where x.tenant_id = p_tenant and x.audit_id = p_audit;
  return jsonb_build_object('audit_id', p_audit, 'can_edit', v_role in ('owner', 'admin', 'manager', 'accountant'),
    'title', coalesce(r.title, ''), 'summary', coalesce(r.summary, ''), 'rating_override', r.rating_override,
    'override_reason', coalesce(r.override_reason, ''), 'status', coalesce(r.status, 'draft'), 'issued_at', r.issued_at,
    'body', case when r.status = 'issued' then r.snapshot else grc.am8362_build(p_tenant, p_audit) end);
end $$;

create or replace function grc.am_report_save(p_tenant uuid, p_audit uuid, p_title text, p_summary text, p_rating_override text,
  p_override_reason text)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform grc.am8360_access(p_tenant, true);
  if p_rating_override is not null and coalesce(trim(p_override_reason), '') = '' then
    raise exception 'Give a reason for changing the rating';
  end if;
  if exists (select 1 from grc.am8362_reports x where x.tenant_id = p_tenant and x.audit_id = p_audit and x.status = 'issued') then
    raise exception 'This report has been issued and can no longer be changed';
  end if;
  insert into grc.am8362_reports (tenant_id, audit_id, title, summary, rating_override, override_reason)
  values (p_tenant, p_audit, coalesce(trim(p_title), ''), coalesce(p_summary, ''), p_rating_override, coalesce(trim(p_override_reason), ''))
  on conflict (tenant_id, audit_id) do update set title = excluded.title, summary = excluded.summary,
    rating_override = excluded.rating_override, override_reason = excluded.override_reason, updated_at = now();
end $$;

create or replace function grc.am_report_issue(p_tenant uuid, p_audit uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare v_body jsonb;
begin
  perform grc.am8360_access(p_tenant, true);
  v_body := grc.am8362_build(p_tenant, p_audit);
  if v_body->>'rating' = 'not_enough_work' and not exists (select 1 from grc.am8362_reports x where x.tenant_id = p_tenant
       and x.audit_id = p_audit and x.rating_override is not null) then
    raise exception 'Finish at least 80%% of the test steps before issuing, or set the rating yourself with a reason';
  end if;
  insert into grc.am8362_reports (tenant_id, audit_id, status, issued_at, issued_by, snapshot)
  values (p_tenant, p_audit, 'issued', now(), auth.uid(), v_body)
  on conflict (tenant_id, audit_id) do update set status = 'issued', issued_at = now(), issued_by = auth.uid(),
    snapshot = excluded.snapshot, updated_at = now()
  where grc.am8362_reports.status = 'draft';
  if not found then raise exception 'This report has already been issued'; end if;
end $$;

revoke all on function grc.am8362_build(uuid, uuid) from public, anon;
revoke all on function grc.am_report(uuid, uuid) from public, anon;
revoke all on function grc.am_report_save(uuid, uuid, text, text, text, text) from public, anon;
revoke all on function grc.am_report_issue(uuid, uuid) from public, anon;
grant execute on function grc.am_report(uuid, uuid) to authenticated;
grant execute on function grc.am_report_save(uuid, uuid, text, text, text, text) to authenticated;
grant execute on function grc.am_report_issue(uuid, uuid) to authenticated;
