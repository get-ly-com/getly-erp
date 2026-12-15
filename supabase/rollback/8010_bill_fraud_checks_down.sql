-- Undo 8010 bill fraud checks.
drop function if exists analytics.ap_fraud_review(uuid, uuid, text, text);
drop function if exists analytics.ap_fraud_settings_save(uuid, numeric, int);
drop function if exists analytics.ap_fraud_report(uuid, int);
drop function if exists analytics.ap_fraud_flags(uuid, int);
drop function if exists analytics.ap_fraud_role(uuid);
drop table if exists analytics.ap_fraud_reviews;
drop table if exists analytics.ap_fraud_settings;
