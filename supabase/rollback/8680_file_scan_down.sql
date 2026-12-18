-- Rollback for 8680 file scanning. Removes the gate first, so every stored file opens again as before
-- (quarantined files included: delete them from storage before rolling back if they must stay closed).
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron')
     and exists (select 1 from cron.job where jobname = 'file-scan-kick') then
    perform cron.unschedule('file-scan-kick');
  end if;
end $$;

drop policy if exists file_scan_gate on storage.objects;
drop trigger if exists file_scan_track on storage.objects;

drop function if exists grc.file_scan_unblock_hash(uuid, bigint);
drop function if exists grc.file_scan_block_hash(uuid, bigint, text);
drop function if exists grc.file_scan_rescan(uuid, bigint);
drop function if exists grc.file_scan_release(uuid, bigint, text);
drop function if exists grc.file_scan_overview(uuid, text);
drop function if exists security.file_scan_kick();
drop function if exists grc.file_scan_srv_record(bigint, text, text, text, text, jsonb, text[], text);
drop function if exists grc.file_scan_srv_claim(text, text, int);
drop function if exists security.file_scan_track();
drop function if exists security.file_scan_open(text, text);
drop function if exists security.file_scan_alert(bigint, text);
drop function if exists security.file_scan_tenant(text);
drop function if exists security.file_name_risk(text);
drop table if exists security.file_hash_blocklist, security.file_scans, security.file_scan_buckets;

delete from security.threat_alerts where rule in ('file_quarantined', 'file_scan_failed');
alter table security.threat_alerts drop constraint if exists threat_alerts_rule_check;
alter table security.threat_alerts add constraint threat_alerts_rule_check
  check (rule in ('new_country', 'odd_hours', 'impossible_travel', 'failed_logins',
                  'bulk_export', 'mass_delete', 'role_grant', 'login_rule'));

notify pgrst, 'reload schema';
