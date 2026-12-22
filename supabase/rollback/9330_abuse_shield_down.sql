-- Undo 9330 (undo 9340 first). Emails that were waiting go out on the next run.
begin;
do $$ declare f text; begin
  foreach f in array array['chat.email_send_queue', 'accounting.send_reminders', 'accounting.send_receipt_emails', 'accounting.ps_send_permit_emails', 'scheduler.send_booking_reminders', 'docs.share_mail', 'docs.sign_verify_send', 'docs.sign_mail', 'hr.candidate_mail', 'crm.start_email', 'marketing.send_queue'] loop
    execute regexp_replace(pg_get_functiondef(to_regproc(f)), '/\*shield\*/.*?/\*shield-end\*/', '', 'g');
  end loop;
end $$;
delete from sysadmin.minute_batch where jobname = 'abuse-shield';
drop trigger shield_name_check on public.tenants;
drop trigger shield_sender_check on marketing.campaigns;
drop trigger shield_sender_check on marketing.settings;
drop trigger shield_sender_check on chat.email_inboxes;
drop function public.platform_shield(text), public.platform_shield_set(uuid, text, text, int), public.platform_shield_save(jsonb), public.sending_status(uuid),
  platform.shield_tick(), platform.shield_scan(), platform.shield_tell(uuid, text, int, jsonb, boolean, boolean, timestamptz), platform.shield_sender_check(), platform.shield_signals(uuid), platform.shield_name_check(), platform.name_like(text), platform.name_plain(text, boolean), platform.mail_add_sends(bigint[]),
  platform.mail_turn(), platform.mail_take(uuid, boolean), platform.mail_auto_room(uuid), platform.mail_full(), platform.mail_ok(uuid), platform.mail_room(uuid), platform.mail_paused(uuid), platform.mail_limit(uuid), platform.shield_patch(text, text, text);
drop table platform.shield_settings, platform.mail_days, platform.shield_companies, platform.shield_names, sysadmin.throwaway_domains;
-- platform.tell_admins stays: 9300 uses it too
commit;
notify pgrst, 'reload schema';
