-- 1072a (note, 2026-11-23): 1070 and 1072 were applied to production together as migration
-- "1070_italy_fatturapa_sdi_and_1072_italy_vault", Italy only, because France (1071) is not applied yet.
-- Differences from 1072 as written:
--   * einvoice.itfr_provider is plpgsql and reads einvoice.fr_profiles only when that table exists
--   * the grants block leaves out the fr_* functions
-- When 1071 is applied, re-run the France lines of 1072's grants block (fr_data, fr_batch, fr_overview,
-- fr_save_profile, fr_save_buyer, fr_flow_save, fr_flow_get, fr_inbound_add, fr_doc, fr_srv_status).
SELECT 1;
