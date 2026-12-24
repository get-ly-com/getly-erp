-- Undo 9480. Segments, questions, answers and how replies were sorted are lost; companies, runs and opt-outs stay.
-- Take the app back to the version before 9480 first: its Discovery screen calls these functions.
delete from sysadmin.module_calls where schema_name = 'discovery' and kind = 'f' and name in ('find_start', 'find_finish', 'check_finish',
  'save_segment', 'remove_segment', 'save_checks', 'save_booking_link', 'finder', 'replies', 'reply_action');
drop function if exists discovery.reply_action(uuid, uuid, text, text), discovery.replies(uuid), discovery.finder(uuid), discovery.save_booking_link(uuid, text),
  discovery.save_checks(uuid, text[]), discovery.remove_segment(uuid, uuid), discovery.save_segment(uuid, uuid, jsonb),
  discovery.check_finish(uuid, uuid, int, numeric, jsonb, text), discovery.find_finish(uuid, uuid, int, int, numeric, jsonb, jsonb, text),
  discovery.find_start(uuid, text, text, uuid, uuid[]), discovery.reply_rows(uuid), discovery.sort_reply(text, text), discovery.reply_text(text), discovery.require_reader(uuid);
drop index if exists chat.email_messages_from_idx;
drop table if exists discovery.reply_marks, discovery.check_answers, discovery.checks, discovery.run_hits;
alter table discovery.settings drop column if exists booking_link;
alter table discovery.prospects drop column if exists segment_id;
alter table discovery.research_runs drop column if exists segment_id, drop column if exists ask;
drop table if exists discovery.segments;
-- The older version only knows three kinds of run; keep the spend on record under the closest one
update discovery.research_runs set mode = 'research' where mode in ('ask', 'similar', 'setup', 'check');
alter table discovery.research_runs drop constraint if exists research_runs_mode_check;
alter table discovery.research_runs add constraint research_runs_mode_check check (mode in ('research', 'watch', 'new'));
