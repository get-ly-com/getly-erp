drop function if exists grc.at8351_delete(uuid, uuid);
drop function if exists grc.at8351_respond(uuid, uuid, text, text);
drop function if exists grc.at8351_save(uuid, jsonb, uuid[]);
drop function if exists grc.at8351_list(uuid);
drop table if exists grc.attestation_responses;
drop table if exists grc.attestations;
