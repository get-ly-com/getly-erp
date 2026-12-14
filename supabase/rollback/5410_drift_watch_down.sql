drop function if exists analytics.drift_contact(uuid, uuid, text);
drop function if exists analytics.drift_watch(uuid);
drop function if exists analytics.drift_rows(uuid);
drop table if exists analytics.drift_contacts;
notify pgrst, 'reload schema';
