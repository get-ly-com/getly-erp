drop function if exists accounting.tax_authority_delete(uuid, uuid);
drop function if exists accounting.tax_authority_log(uuid, uuid, text, text, text, text, text);
drop function if exists accounting.tax_authority_save(uuid, jsonb);
drop function if exists accounting.tax_authority_overview(uuid);
drop function if exists accounting.tc8040_reasons(accounting.tax_authority_links, text);
drop table if exists accounting.tax_authority_submissions;
drop table if exists accounting.tax_authority_links;
drop function if exists accounting.tc8040_role(uuid, boolean);
