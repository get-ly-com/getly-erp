-- 6424: Employee engagement surveys (gap register, Employee Management, "Employee engagement
-- surveys" - MEDIUM). Wave 13 closing audit.
--
-- WHAT WAS CHECKED LIVE (read-only, via Supabase MCP execute_sql against tgnlwebvbuppafytztym):
--   hr.surveys, hr.survey_questions, hr.survey_respondents, hr.survey_responses, hr.survey_answers
--   already exist live with seed rows. RLS is enabled on all five, but each has only ONE policy:
--   "access_view", a RESTRICTIVE SELECT keyed to access.readable_tenants('hr.view'). Postgres RLS
--   denies a command outright when only RESTRICTIVE policies exist for it and no PERMISSIVE policy
--   grants it -- so as found, SELECT was unreachable for every role on all five tables (nothing to
--   AND the restriction against), and INSERT/UPDATE/DELETE had zero policies at all (fully denied).
--   This matches the same gap already seen and fixed for hr.key_roles/hr.successors in 6410, except
--   6410's sibling tables already had their PERMISSIVE read grant from elsewhere -- these five do
--   not, so this migration adds it too, not just the writes.
--   hr.surveys.anonymous is a plain boolean the organiser sets per survey; hr.survey_responses.user_id
--   is nullable and, in the live seed data, is NULL on every response belonging to an anonymous
--   survey and set on every response belonging to a named one -- the application layer (not this
--   migration) is the only thing that can break that link, so the RLS below is written to never let
--   anyone (including the original respondent) read an anonymous response back by identity, because
--   no identity is stored for it to read back.
--   public.tenant_members.role is confirmed CHECK-constrained to owner/admin/accountant/viewer only.
--   hr-service (grep -ril survey backend/services/hr-service) had zero references to any of these
--   five tables before this branch; succession.js (6410) and competency-certs.js were read as the
--   sibling pattern for route shape and the owner/admin write convention.
--
-- DATA MODEL READ: hr.survey_respondents is the send/assign list (who a survey went to), not a
-- submission -- it carries no "has responded" flag and is never written to by a respondent. A
-- submission is one row in hr.survey_responses plus its hr.survey_answers rows; nothing links a
-- response row back to a survey_respondents row, by design, so anonymity is never bypassable later
-- even by an admin.
--
-- POLICY SHAPE:
--   owner/admin: full read/write on all five tables for their tenant (manage surveys/questions,
--   send/manage the respondent list, read every response and answer for the aggregate report).
--   respondent (any tenant member who appears in hr.survey_respondents for that survey): may read
--   the survey and its questions, may read their own respondent-list row, may insert their own
--   response/answers while the survey is open, and may read back their OWN response/answers only
--   when the survey is not anonymous (user_id = their own auth.uid()) -- an anonymous response can
--   never be read back by anyone but owner/admin, and even then only in aggregate via the summary
--   endpoint, never attributed to a person.
--   No respondent may update or delete a survey, a question, the respondent list, or any response or
--   answer (including their own) -- submissions are append-only, same deterministic, no-AI
--   convention as every other gap-closure migration in this repo.
--
-- NOT APPLIED. Live database apply needs the founder's yes.
-- Undo:
--   drop function if exists hr.can_submit_survey(uuid, uuid, uuid);
--   drop function if exists hr.is_survey_respondent(uuid, uuid);
--   drop policy if exists surveys_tenant_rows on hr.surveys;
--   drop policy if exists surveys_respondent_view on hr.surveys;
--   drop policy if exists surveys_write_owner_admin on hr.surveys;
--   drop policy if exists surveys_update_owner_admin on hr.surveys;
--   drop policy if exists surveys_delete_owner_admin on hr.surveys;
--   drop policy if exists survey_questions_admin_view on hr.survey_questions;
--   drop policy if exists survey_questions_respondent_view on hr.survey_questions;
--   drop policy if exists survey_questions_write_owner_admin on hr.survey_questions;
--   drop policy if exists survey_questions_update_owner_admin on hr.survey_questions;
--   drop policy if exists survey_questions_delete_owner_admin on hr.survey_questions;
--   drop policy if exists survey_respondents_admin_view on hr.survey_respondents;
--   drop policy if exists survey_respondents_self_view on hr.survey_respondents;
--   drop policy if exists survey_respondents_write_owner_admin on hr.survey_respondents;
--   drop policy if exists survey_respondents_delete_owner_admin on hr.survey_respondents;
--   drop policy if exists survey_responses_admin_view on hr.survey_responses;
--   drop policy if exists survey_responses_self_view on hr.survey_responses;
--   drop policy if exists survey_responses_write_owner_admin on hr.survey_responses;
--   drop policy if exists survey_responses_write_self on hr.survey_responses;
--   drop policy if exists survey_answers_admin_view on hr.survey_answers;
--   drop policy if exists survey_answers_self_view on hr.survey_answers;
--   drop policy if exists survey_answers_write_owner_admin on hr.survey_answers;
--   drop policy if exists survey_answers_write_self on hr.survey_answers;
--   alter table hr.survey_responses alter column user_id drop default;

alter table hr.surveys enable row level security;
alter table hr.survey_questions enable row level security;
alter table hr.survey_respondents enable row level security;
alter table hr.survey_responses enable row level security;
alter table hr.survey_answers enable row level security;

-- hr.surveys.created_by already defaults to auth.uid() (seen live); mirror that for the submitter of
-- an identified response so the app never has to know or guess the signed-in user's id itself.
alter table hr.survey_responses alter column user_id set default auth.uid();

-- ---------------------------------------------------------------- helper functions (mirrors the
-- house convention: access.readable_tenants, hr.my_tenant_ids, comp.is_self are the same shape)

create or replace function hr.is_survey_respondent(p_survey uuid, p_tenant uuid)
returns boolean
language sql
stable
security definer
set search_path to ''
as $$
  select exists (
    select 1 from hr.survey_respondents r
    where r.survey_id = p_survey and r.tenant_id = p_tenant and r.user_id = auth.uid()
  );
$$;

-- True only for the exact (survey, would-be user_id) combination a submission is allowed to use:
-- the signed-in user must be an assigned respondent, the survey must be open today, and the user_id
-- the row would carry must match what the survey's anonymity calls for (NULL if anonymous, their own
-- id otherwise). This is the single gate both the response insert and the matching answers insert use.
create or replace function hr.can_submit_survey(p_survey uuid, p_tenant uuid, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path to ''
as $$
  select hr.is_survey_respondent(p_survey, p_tenant)
    and exists (
      select 1 from hr.surveys s
      where s.id = p_survey and s.tenant_id = p_tenant and s.status = 'open'
        and current_date between s.opens_on and s.closes_on
        and ((s.anonymous and p_user is null) or (not s.anonymous and p_user = auth.uid()))
    );
$$;

grant execute on function hr.is_survey_respondent(uuid, uuid) to authenticated;
grant execute on function hr.can_submit_survey(uuid, uuid, uuid) to authenticated;

-- ---------------------------------------------------------------- hr.surveys

drop policy if exists surveys_tenant_rows on hr.surveys;
create policy surveys_admin_view on hr.surveys
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists surveys_respondent_view on hr.surveys;
create policy surveys_respondent_view on hr.surveys
  for select to authenticated
  using (hr.is_survey_respondent(id, tenant_id));

drop policy if exists surveys_write_owner_admin on hr.surveys;
create policy surveys_write_owner_admin on hr.surveys
  for insert to authenticated
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists surveys_update_owner_admin on hr.surveys;
create policy surveys_update_owner_admin on hr.surveys
  for update to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists surveys_delete_owner_admin on hr.surveys;
create policy surveys_delete_owner_admin on hr.surveys
  for delete to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

-- ---------------------------------------------------------------- hr.survey_questions

drop policy if exists survey_questions_admin_view on hr.survey_questions;
create policy survey_questions_admin_view on hr.survey_questions
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists survey_questions_respondent_view on hr.survey_questions;
create policy survey_questions_respondent_view on hr.survey_questions
  for select to authenticated
  using (hr.is_survey_respondent(survey_id, tenant_id));

drop policy if exists survey_questions_write_owner_admin on hr.survey_questions;
create policy survey_questions_write_owner_admin on hr.survey_questions
  for insert to authenticated
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists survey_questions_update_owner_admin on hr.survey_questions;
create policy survey_questions_update_owner_admin on hr.survey_questions
  for update to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists survey_questions_delete_owner_admin on hr.survey_questions;
create policy survey_questions_delete_owner_admin on hr.survey_questions
  for delete to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

-- ---------------------------------------------------------------- hr.survey_respondents (send/assign list)

drop policy if exists survey_respondents_admin_view on hr.survey_respondents;
create policy survey_respondents_admin_view on hr.survey_respondents
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists survey_respondents_self_view on hr.survey_respondents;
create policy survey_respondents_self_view on hr.survey_respondents
  for select to authenticated
  using (user_id = auth.uid());

drop policy if exists survey_respondents_write_owner_admin on hr.survey_respondents;
create policy survey_respondents_write_owner_admin on hr.survey_respondents
  for insert to authenticated
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists survey_respondents_delete_owner_admin on hr.survey_respondents;
create policy survey_respondents_delete_owner_admin on hr.survey_respondents
  for delete to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

-- ---------------------------------------------------------------- hr.survey_responses (append-only submissions)

drop policy if exists survey_responses_admin_view on hr.survey_responses;
create policy survey_responses_admin_view on hr.survey_responses
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

-- Only an identified response (user_id not null) can ever be read back by its own submitter; an
-- anonymous one (user_id null) never matches auth.uid(), so nobody can read "their own" anonymous
-- answer back -- that is the anonymity guarantee, not a bug.
drop policy if exists survey_responses_self_view on hr.survey_responses;
create policy survey_responses_self_view on hr.survey_responses
  for select to authenticated
  using (user_id = auth.uid());

drop policy if exists survey_responses_write_owner_admin on hr.survey_responses;
create policy survey_responses_write_owner_admin on hr.survey_responses
  for insert to authenticated
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists survey_responses_write_self on hr.survey_responses;
create policy survey_responses_write_self on hr.survey_responses
  for insert to authenticated
  with check (hr.can_submit_survey(survey_id, tenant_id, user_id));

-- ---------------------------------------------------------------- hr.survey_answers (append-only)

drop policy if exists survey_answers_admin_view on hr.survey_answers;
create policy survey_answers_admin_view on hr.survey_answers
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists survey_answers_self_view on hr.survey_answers;
create policy survey_answers_self_view on hr.survey_answers
  for select to authenticated
  using (exists (
    select 1 from hr.survey_responses r
    where r.id = survey_answers.response_id and r.tenant_id = survey_answers.tenant_id and r.user_id = auth.uid()
  ));

drop policy if exists survey_answers_write_owner_admin on hr.survey_answers;
create policy survey_answers_write_owner_admin on hr.survey_answers
  for insert to authenticated
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

-- A respondent may attach answers only to a response that is their own identified submission, or to
-- an anonymous response for a survey they are (still) an assigned respondent of -- the same reasoning
-- as hr.can_submit_survey, applied to the response that was just created in the same request.
drop policy if exists survey_answers_write_self on hr.survey_answers;
create policy survey_answers_write_self on hr.survey_answers
  for insert to authenticated
  with check (exists (
    select 1 from hr.survey_responses r
    where r.id = survey_answers.response_id and r.tenant_id = survey_answers.tenant_id
      and (r.user_id = auth.uid() or (r.user_id is null and hr.is_survey_respondent(r.survey_id, survey_answers.tenant_id)))
  ));

grant select, insert, update, delete on hr.surveys to authenticated;
grant select, insert, update, delete on hr.survey_questions to authenticated;
grant select, insert, delete on hr.survey_respondents to authenticated;
grant select, insert on hr.survey_responses to authenticated;
grant select, insert on hr.survey_answers to authenticated;

notify pgrst, 'reload schema';
