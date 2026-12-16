-- Undo 8330 Quality records.
drop function if exists mfg.qm_overview(uuid, int);
drop function if exists mfg.qm_supplier_scores(uuid, date);
drop function if exists mfg.qm_delete(uuid, text, uuid);
drop function if exists mfg.qm_add_cost(uuid, text, numeric, date, text);
drop function if exists mfg.qm_save_audit(uuid, uuid, jsonb);
drop function if exists mfg.qm_save_capa(uuid, uuid, jsonb);
drop function if exists mfg.qm_save_ncr(uuid, uuid, jsonb);
drop function if exists mfg.qm_txt(jsonb, text, int);
drop function if exists mfg.qm_role(uuid);
drop table if exists mfg.qm_costs;
drop table if exists mfg.qm_audits;
drop table if exists mfg.qm_capas;
drop table if exists mfg.qm_ncrs;
