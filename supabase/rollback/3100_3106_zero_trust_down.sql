-- Undo 3100-3106 (zero-trust security). Drops the grc.zt_* functions and the whole security schema.
-- Vault secrets created through grc.zt_add_secret are removed too (their names start with 'zt:').

drop function if exists grc.zt_policies(uuid);
drop function if exists grc.zt_save_policy(uuid, text, jsonb, text, int, text, boolean, bigint);
drop function if exists grc.zt_evaluate(uuid, text, text, bigint, jsonb);
drop function if exists grc.zt_request_log(uuid, int);
drop function if exists grc.zt_permissions(uuid);
drop function if exists grc.zt_check_permission(uuid, text, text, uuid, bigint);
drop function if exists grc.zt_can_self_approve(uuid, text);
drop function if exists grc.zt_fraud_overview(uuid);
drop function if exists grc.zt_resolve_activity(uuid, bigint, text);
drop function if exists grc.zt_anomalies(uuid);
drop function if exists grc.zt_secrets(uuid);
drop function if exists grc.zt_add_secret(uuid, text, text, text, text, int);
drop function if exists grc.zt_rotate_secret(uuid, bigint, text, text);
drop function if exists grc.zt_install_defaults(uuid);

delete from vault.secrets where name like 'zt:%';

drop schema if exists security cascade;

notify pgrst, 'reload schema';
