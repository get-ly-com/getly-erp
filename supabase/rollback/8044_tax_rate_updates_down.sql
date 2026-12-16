drop function if exists accounting.tax_rate_notice_decide(uuid, uuid, text);
drop function if exists accounting.tax_rate_notice_add(uuid, text, text, numeric, numeric, date, text);
drop function if exists accounting.tax_rate_updates(uuid);
drop table if exists accounting.tax_rate_notice_status;
drop table if exists accounting.tax_rate_notices;
