drop function if exists analytics.gl8002_unmatch(uuid, uuid);
drop function if exists analytics.gl8002_confirm(uuid, uuid, uuid, int, text);
drop function if exists analytics.gl8002_review(uuid, uuid, int);
drop function if exists analytics.gl8002_accounts(uuid);
drop table if exists accounting.gl_recon_matches;
