-- 6367: Diversity analytics report source (hr-service /diversity).
--
-- NOTE ON NUMBERING: migration 8101_hr_diversity_analytics.sql (commit a56e014de, "Recruitment & ATS
-- gap features 8100-8109") already shipped hr.applicant_self_id, hr.save_applicant_self_id and
-- hr.diversity_report on master/live, in a higher-numbered batch that is not yet merged into this
-- branch's history. This migration is chosen as 6367 to fit this branch's own sequence (last used:
-- 6357_tax_authority_framework.sql), picked so it does NOT collide with 8101: it does not recreate
-- hr.applicant_self_id, hr.applicant_stage_events, hr.save_applicant_self_id or hr.diversity_report,
-- and it does not touch their RLS. It assumes those objects, plus hr.is_manager and hr.applicants,
-- already exist (they do on live and on master) -- this migration is additive only.
--
-- Why a second function instead of reusing hr.diversity_report (8101): that function does the
-- suppression and four-fifths-rule math inline in SQL, with no unit tests, and its suppression only
-- hides groups under 5 -- it does NOT hide the next-smallest group when exactly one group is hidden,
-- unlike pay-equity's suppression (migration 6290). hr.diversity_source below returns only the raw,
-- already-access-controlled rows; all suppression and four-fifths math moves to JS
-- (diversity-calc.js), where it is covered by diversity-calc.test.js, including that extra rule.
-- A future integration should fold these two into one and drop whichever report function is not kept.
--
-- Privacy: owners and admins only (hr.is_manager), same restriction as hr.pay_equity_source (6290)
-- and hr.diversity_report (8101). Self-ID values never leave this function per applicant except to
-- owners/admins, and the caller (diversity-calc.js) never returns a cell with fewer than
-- MIN_GROUP_SIZE (5) people, or the next-smallest when exactly one group would otherwise be hidden.
--
-- Additive only. Undo: drop function hr.diversity_source(uuid, date, date);

create or replace function hr.diversity_source(p_tenant uuid, p_from date, p_to date)
returns json
language plpgsql
stable
security definer
set search_path to ''
as $$
begin
  if not hr.is_manager(p_tenant) then
    raise exception 'Only owners and admins can see diversity totals' using errcode = '42501';
  end if;

  return (
    select coalesce(json_agg(json_build_object(
      'applicant_id', a.id,
      'stage', a.stage,
      'gender', s.gender,
      'age_band', s.age_band,
      'disability', s.disability,
      'ethnic_group', s.ethnic_group
    ) order by a.id), '[]'::json)
    from hr.applicants a
    left join hr.applicant_self_id s on s.applicant_id = a.id and s.tenant_id = a.tenant_id
    where a.tenant_id = p_tenant
      and a.created_at::date between coalesce(p_from, '1900-01-01'::date) and coalesce(p_to, current_date)
  );
end;
$$;

revoke all on function hr.diversity_source(uuid, date, date) from public, anon;
grant execute on function hr.diversity_source(uuid, date, date) to authenticated;

notify pgrst, 'reload schema';
