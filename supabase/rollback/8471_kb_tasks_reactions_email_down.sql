-- Undo 8471. Restores the 8470 versions of kb_comments_list and kb_inbox_list by re-running them from 8470 afterwards.
select cron.unschedule('kb-daily-digest') where exists (select 1 from cron.job where jobname = 'kb-daily-digest');
drop trigger if exists kb_inbox_email on docs.kb_inbox;
drop function if exists docs.kb_email_pref_get(uuid), docs.kb_email_pref_set(uuid, text), docs.kb_tasks_list(uuid, uuid),
  docs.kb_my_tasks(uuid), docs.kb_task_save(uuid, uuid, uuid, text, uuid, date), docs.kb_task_manage(uuid, uuid, text),
  docs.kb_comment_react(uuid, uuid, text), docs.kb_send_digests(), docs.kb_inbox_after_insert(),
  docs.kb_email_send(uuid, uuid, text, text[], uuid), docs.kb_email_line(docs.kb_inbox), docs.kb_email_mode(uuid, uuid),
  docs.kb_task_json(docs.kb_tasks, text);
delete from docs.kb_inbox where kind in ('task', 'task_done');
alter table docs.kb_inbox drop column if exists task_id, drop column if exists emailed_at;
alter table docs.kb_inbox drop constraint if exists kb_inbox_kind_check;
alter table docs.kb_inbox add constraint kb_inbox_kind_check check (kind in ('edit', 'comment', 'reply', 'mention'));
drop table if exists docs.kb_email_prefs, docs.kb_reactions, docs.kb_tasks;
-- then re-run the kb_comments_list and kb_inbox_list definitions from 8470_kb_collaboration.sql
