-- Undo 8790. Deletes every secure message and the settings; the lines on tickets stay.
select cron.unschedule('secure-messages-purge') where exists (select 1 from cron.job where jobname = 'secure-messages-purge');
drop function if exists marketing.secure_message_take(text, text, text, text), marketing.secure_message_done(text, text), marketing.secure_message_look(text), marketing.portal_secure_send(text, jsonb),
  marketing.portal_secure(text), marketing.portal_secure_ticket(uuid, uuid, text, int);
drop function if exists chat.secure_messages_purge(), chat.save_secure_settings(uuid, jsonb), chat.get_secure_settings(uuid),
  chat.delete_secure_message(uuid, uuid), chat.list_secure_messages(uuid), chat.create_secure_message(uuid, jsonb), chat.secure_view_check(uuid),
  chat.secure_until(text), chat.secure_message_save(chat.secure_messages, jsonb), chat.secure_message_mail(chat.secure_messages, text),
  chat.secure_message_end(uuid, text), chat.secure_state(chat.secure_messages), chat.secure_settings_row(uuid);
drop table if exists chat.secure_messages, chat.secure_settings;
