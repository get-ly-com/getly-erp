-- Undo 9210. Candidate links stop working and the record of candidate emails is removed. Applicants, interviews and offers stay.
begin;
drop trigger if exists candidate_applied on hr.applicants;
drop trigger if exists candidate_stage on hr.applicants;
drop trigger if exists candidate_interview on hr.interviews;
drop trigger if exists candidate_offer on hr.offers;
drop trigger if exists candidate_keep_decline on hr.offers;
drop function if exists public.candidate_answer_offer(text, uuid, boolean, text), public.candidate_status(text);
drop function if exists hr.candidate_by_token(text), hr.candidate_link(uuid, uuid, boolean), hr.candidate_settings_save(uuid, boolean, boolean),
  hr.candidate_settings_get(uuid), hr.candidate_on_offer(), hr.candidate_keep_decline(), hr.candidate_on_interview(), hr.candidate_on_applicant(), hr.candidate_place(hr.interviews),
  hr.candidate_when(uuid, timestamptz), hr.candidate_mail(hr.applicants, text, uuid, text, text), hr.candidate_mail_limit(uuid),
  hr.candidate_token(hr.applicants), hr.candidate_greeting(text), hr.candidate_settings_of(uuid);
drop table if exists hr.candidate_sends, hr.candidate_tokens, hr.candidate_settings;
commit;
notify pgrst, 'reload schema';
