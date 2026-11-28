-- 1599: Quiz results by question for a course.
-- Shows a course manager how people did on the quiz: how many passed first time, how many tries it
-- took, and for each question how often it was answered right and the wrong answer picked most.
-- A question most people miss points to a lesson that needs work or a question that needs rewording.
-- Rules only (counts over learning.attempts), no AI. Read-only: no new tables, no data changes.
-- Rebuilt from the Nov 26 "learning ROI" idea (the draft made a separate hcos schema with random() scores).
-- Additive only: one new function. Undo: supabase/rollback/1599_learning_quiz_results_down.sql

create or replace function learning.quiz_results(p_tenant uuid, p_course uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
declare
  c learning.courses;
  v_out json;
begin
  perform learning.require_manager(p_tenant);
  c := learning.course_of(p_tenant, p_course);

  with att as (
    -- Every quiz try on this course; n = 1 is the person's first try at this assignment.
    select t.id, t.assignment_id, t.score, t.passed, t.answers,
      row_number() over (partition by t.assignment_id order by t.taken_at, t.id) as n
    from learning.attempts t
    join learning.assignments a on a.id = t.assignment_id
    where a.tenant_id = p_tenant and a.course_id = c.id and t.tenant_id = p_tenant
  ), per as (
    select assignment_id, bool_or(passed) as passed,
      min(n) filter (where passed) as tries_to_pass,
      bool_or(passed and n = 1) as first_pass
    from att group by assignment_id
  ), picks as (
    -- One row per question answered in a try. Questions added after a try are not counted for it.
    select q.id as qid, att.n,
      case when (att.answers ->> q.id::text) ~ '^\d+$' then (att.answers ->> q.id::text)::int end as pick
    from learning.questions q
    join att on jsonb_typeof(att.answers) = 'object' and att.answers ? q.id::text
    where q.course_id = c.id
  ), qs as (
    select q.id, q.position, q.options, q.answer,
      count(p.qid) as answered,
      count(p.qid) filter (where p.pick = q.answer) as right_count,
      count(p.qid) filter (where p.n = 1) as first_answered,
      count(p.qid) filter (where p.n = 1 and p.pick = q.answer) as first_right
    from learning.questions q
    left join picks p on p.qid = q.id
    where q.course_id = c.id
    group by q.id
  ), wrong as (
    select distinct on (p.qid) p.qid, p.pick, count(*) as times
    from picks p join learning.questions q on q.id = p.qid
    where p.pick is not null and p.pick <> q.answer
    group by p.qid, p.pick
    order by p.qid, count(*) desc, p.pick
  )
  select json_build_object(
    'attempts', (select count(*) from att),
    'people', (select count(*) from per),
    'passed', (select count(*) from per where passed),
    'first_try_pass', (select count(*) from per where first_pass),
    'avg_tries_to_pass', (select round(avg(tries_to_pass), 1) from per where passed),
    'avg_first_score', (select round(avg(score)) from att where n = 1),
    'questions', coalesce((select json_agg(json_build_object(
        'id', qs.id,
        'answered', qs.answered,
        'right', qs.right_count,
        'right_pct', case when qs.answered > 0 then round(100.0 * qs.right_count / qs.answered) end,
        'first_answered', qs.first_answered,
        'first_right_pct', case when qs.first_answered > 0 then round(100.0 * qs.first_right / qs.first_answered) end,
        'common_wrong', case when w.qid is null then null else json_build_object(
          'option', w.pick, 'text', qs.options ->> w.pick, 'times', w.times) end
      ) order by qs.position, qs.id)
      from qs left join wrong w on w.qid = qs.id), '[]'::json)
  ) into v_out;
  return v_out;
end;
$$;

revoke all on function learning.quiz_results(uuid, uuid) from public, anon;
grant execute on function learning.quiz_results(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
