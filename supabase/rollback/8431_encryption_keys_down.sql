drop function if exists public.enc_key_rotate(uuid, uuid, text, text);
drop function if exists public.enc_key_save(uuid, uuid, text, text, text, text, int, text);
drop function if exists public.enc_overview(uuid);
drop table if exists security.enc_key_rotations;
drop table if exists security.enc_keys;
drop function if exists security.enc_rotations_append_only();
