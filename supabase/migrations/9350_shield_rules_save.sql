-- 9350: saving the Abuse Shield rules. Calls from the app may not change a table without a "where" (the safeupdate setting), so
-- the Save button on the Rules tab was refused. Same function as 9330, with the one row named.
-- Undo: supabase/rollback/9350_shield_rules_save_down.sql
create or replace function public.platform_shield_save(p jsonb) returns void language plpgsql volatile security definer set search_path to '' as $$
declare v_admin uuid := sysadmin.require_admin(); s platform.shield_settings;
begin
  select * into s from platform.shield_settings for update;
  s := jsonb_populate_record(s, coalesce(p, '{}') - 'id' - 'updated_at' - 'updated_by');
  if s.free_new > s.free_daily or s.paid_new > s.paid_daily then raise exception 'The limit for new companies can''t be higher than the usual one' using errcode = '22023'; end if;
  update platform.shield_settings set free_new = s.free_new, free_daily = s.free_daily, paid_new = s.paid_new, paid_daily = s.paid_daily, new_days = s.new_days, pause_score = s.pause_score,
    auto_pause = s.auto_pause, name_check = s.name_check, throwaway_check = s.throwaway_check, human_check = s.human_check, updated_at = now(), updated_by = v_admin where id;
  perform sysadmin.log('shield_settings', null, null, coalesce(p, '{}'));
end $$;
