-- Undo 8800. Roll the app back first.
begin;
select cron.unschedule('shield-hits-purge');
drop function if exists grc.shield_access(uuid), grc.shield_overview(uuid, int, text), grc.shield_save_settings(uuid, jsonb),
grc.shield_add_rules(uuid, text, text[], text, text, int), grc.shield_rule_active(uuid, uuid, boolean),
grc.shield_rule_delete(uuid, uuid), grc.shield_new_key(uuid), grc.shield_ip_history(uuid, text),
public.guard_shield_load(text, text, text), public.guard_shield_log(text, uuid, jsonb),
public.guard_shield_network(text, bigint, text, text[]), security.shield_scope(uuid), security.shield_clean(text, text),
security.shield_clean_url(text), security.shield_purge(),
security.shield_covers(text, inet), security.shield_platform_guard(), public.guard_shield_ranges(text, bigint);
drop table if exists security.shield_hits, security.shield_rules, security.shield_settings, security.shield_networks;
commit;
