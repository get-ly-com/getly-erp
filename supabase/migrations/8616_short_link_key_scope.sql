-- 8616: let the messaging server key open public.short_link_hit (8615), which the /go/[code] page calls.
-- Server keys only open functions whose names start with one of their scopes (sysadmin.server_key_check, 3212).
-- Undo: update sysadmin.server_keys set scopes = array_remove(scopes, 'public.short_link_') where name = 'messaging';
update sysadmin.server_keys
   set scopes = scopes || array(select s from unnest(array['public.short_link_']) s where s <> all (scopes))
 where name = 'messaging';
