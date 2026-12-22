-- Undo 9030. Requests, signatures and history stay. The wider lists of event, record and signature kinds stay too,
-- because rows may already use them. People who get a copy, reminder settings and page text are removed.
-- The esign Edge Function and the app must go back to their earlier versions first.
begin;
create function docs.sign_swap(p_name text, p_old text, p_new text) returns void language plpgsql set search_path to '' as $$
declare v_def text := pg_get_functiondef((select oid from pg_proc where pronamespace = 'docs'::regnamespace and proname = p_name));
begin
  if position(p_old in v_def) = 0 then raise exception 'docs.% is not the text this undo expects; look at it before going on', p_name; end if;
  execute replace(v_def, p_old, p_new);
end $$;
select docs.sign_swap('sign_verify_state', $q$docs.sign_code_usable(s, r)$q$, $q$r.status = 'sent' AND s.status IN ('ready', 'waiting') AND (r.expires_at IS NULL OR r.expires_at >= now())$q$);
select docs.sign_swap('sign_verify_state', $q$'signer_name', s.name, 'signed', s.status = 'signed',$q$, $q$'signer_name', s.name,$q$);
select docs.sign_swap('sign_verify_send', $q$IF NOT docs.sign_code_usable(s, r) THEN$q$, $q$IF r.status <> 'sent' OR s.status NOT IN ('ready', 'waiting') OR r.expires_at < now() THEN$q$);
select docs.sign_swap('sign_verify_check', $q$IF NOT docs.sign_code_usable(s, r) THEN$q$, $q$IF r.status <> 'sent' OR s.status NOT IN ('ready', 'waiting') OR r.expires_at < now() THEN$q$);
select docs.sign_swap('sign_open', $q$WHEN v_request.status = 'cancelled' AND v_request.closed_reason LIKE 'The link ran out%' THEN 'expired'
    WHEN v_request.status = 'cancelled' THEN 'cancelled'$q$, $q$WHEN v_request.status = 'cancelled' THEN 'cancelled'$q$);
select docs.sign_swap('sign_record_signature', $q$  if docs.sign_verify_method_of(v_signer) <> 'none' then
    raise exception '% must confirm an emailed code, so only they can sign', v_signer.name;
  end if;
  if length(btrim(coalesce(p_reference, ''))) = 0 then$q$, $q$  if length(btrim(coalesce(p_reference, ''))) = 0 then$q$);
drop function docs.sign_swap(text, text, text);
drop function docs.sign_code_usable(docs.sign_signers, docs.sign_requests);
drop index if exists docs.sign_events_emailed;
drop function if exists docs.sign_mail_limit(uuid);
select cron.unschedule('docs-sign-tick') where exists (select 1 from cron.job where jobname = 'docs-sign-tick');
drop trigger if exists sign_turn_mail on docs.sign_signers;
drop trigger if exists sign_closed on docs.sign_requests;
drop trigger if exists sign_copy_mail on docs.sign_requests;
drop trigger if exists sign_request_guard on docs.sign_requests;
drop function if exists docs.sign_settings_get(uuid);
drop function if exists docs.sign_settings_save(uuid,jsonb);
drop function if exists docs.sign_record_get(uuid,text,uuid);
drop function if exists docs.sign_sources(uuid,text,text);
drop function if exists docs.sign_start(uuid,jsonb);
drop function if exists docs.sign_save(uuid,uuid,jsonb);
drop function if exists docs.sign_apply_options(uuid,uuid,jsonb);
drop function if exists docs.sign_more(uuid,uuid);
drop function if exists docs.sign_base_file(uuid,uuid);
drop function if exists docs.sign_turn_mail();
drop function if exists docs.sign_invite(uuid,text);
drop function if exists docs.sign_closed();
drop function if exists docs.sign_copy_mail();
drop function if exists docs.sign_request_guard();
drop function if exists docs.sign_tick();
drop function if exists docs.sign_apply_record(docs.sign_requests);
drop function if exists docs.sign_tell_owner(docs.sign_requests,text,text);
drop function if exists docs.sign_mail(docs.sign_requests,uuid,text,text,text);
drop function if exists docs.sign_final_note(uuid,uuid,boolean);
drop function if exists docs.sign_final_file(uuid,uuid);
drop function if exists docs.sign_download_log(text,boolean,text,text);
drop function if exists docs.sign_download_info(text);
drop function if exists docs.sign_final_json(uuid);
drop function if exists docs.sign_record_print(uuid,text,uuid);
drop function if exists docs.sign_record_perm(uuid,text);
drop function if exists docs.sign_words(uuid,text,jsonb);
drop function if exists docs.sign_default_wording();
drop function if exists docs.sign_settings_of(uuid);
drop table if exists docs.sign_copies;
drop table if exists docs.sign_settings;
alter table docs.sign_requests drop column if exists remind_days, drop column if exists expire_days, drop column if exists base_document_id,
  drop column if exists prep, drop column if exists record_print;
alter table docs.sign_signers drop column if exists invited_at, drop column if exists auto_reminders;
CREATE OR REPLACE FUNCTION docs.sign_remind(p_tenant uuid, p_request uuid, p_signer uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_request docs.sign_requests := docs.sign_locked(p_tenant, p_request);
  v_signer docs.sign_signers;
BEGIN
  /*genome-track*/ BEGIN PERFORM platform.track('docs.sign_remind', p_tenant); EXCEPTION WHEN OTHERS THEN NULL; END; /*genome-track-end*/
  IF v_request.status <> 'sent' THEN
    RAISE EXCEPTION 'Only a request that is waiting for signatures can have reminders';
  END IF;
  SELECT * INTO v_signer FROM docs.sign_signers WHERE id = p_signer AND request_id = p_request FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'That signer was not found';
  END IF;
  IF v_signer.status <> 'ready' THEN
    RAISE EXCEPTION '% isn''t due to sign yet, or already has', v_signer.name;
  END IF;
  IF v_signer.reminded_at > now() - interval '10 minutes' THEN
    RAISE EXCEPTION 'You reminded % a few minutes ago. Give them a little time.', v_signer.name;
  END IF;
  UPDATE docs.sign_signers SET reminded_at = now() WHERE id = p_signer;
  PERFORM docs.sign_event(v_request, p_signer, 'reminded', 'Reminder for ' || v_signer.name);
  RETURN json_build_object('name', v_signer.name, 'phone', v_signer.phone, 'email', v_signer.email, 'token', v_signer.token);
END;
$function$;
CREATE OR REPLACE FUNCTION docs.sign_send(p_tenant uuid, p_request uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_request docs.sign_requests := docs.sign_locked(p_tenant, p_request);
  v_missing TEXT;
BEGIN
  IF v_request.status <> 'draft' THEN
    RAISE EXCEPTION 'This request has already been sent';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM docs.sign_signers WHERE request_id = p_request) THEN
    RAISE EXCEPTION 'Add at least one signer';
  END IF;
  SELECT string_agg(s.name, ', ' ORDER BY s.position) INTO v_missing FROM docs.sign_signers s
  WHERE s.request_id = p_request AND NOT EXISTS (SELECT 1 FROM docs.sign_fields f WHERE f.signer_id = s.id AND f.kind = 'signature');
  IF v_missing IS NOT NULL THEN
    RAISE EXCEPTION 'Place a signature field for %', v_missing;
  END IF;
  -- 4282: an emailed code needs an email address
  SELECT string_agg(s.name, ', ' ORDER BY s.position) INTO v_missing FROM docs.sign_signers s
  JOIN docs.sign_verify_settings vs ON vs.request_id = s.request_id AND vs.position = s.position
  WHERE s.request_id = p_request AND vs.method = 'email' AND coalesce(s.email, '') = '';
  IF v_missing IS NOT NULL THEN
    RAISE EXCEPTION 'Add an email address for % (they must confirm a code sent by email)', v_missing;
  END IF;
  UPDATE docs.sign_signers SET token = docs.new_token(),
    status = CASE WHEN NOT v_request.sequential OR position = 1 THEN 'ready' ELSE 'waiting' END
  WHERE request_id = p_request;
  UPDATE docs.sign_requests SET status = 'sent', sent_at = now(), updated_at = now(),
    expires_at = coalesce(expires_at, now() + interval '30 days')
  WHERE id = p_request RETURNING * INTO v_request;
  PERFORM docs.sign_event(v_request, NULL, 'sent',
    (SELECT count(*) FROM docs.sign_signers WHERE request_id = p_request) || ' signer(s), ' ||
    CASE WHEN v_request.sequential THEN 'in order' ELSE 'in any order' END);
END;
$function$;
commit;
notify pgrst, 'reload schema';
