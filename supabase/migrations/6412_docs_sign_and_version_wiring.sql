-- 6412_docs_sign_and_version_wiring.sql
-- NOT APPLIED. Live database apply needs the founder's yes.
--
-- Closing-audit wave 12: two closed register items in category 40 (Document Management,
-- both MEDIUM) -- "Electronic signatures" and "Advanced versioning" -- had real tables
-- live (docs.sign_requests/signers/templates/fields/events/verifications/verify_settings,
-- docs.versions/version_approvals) but backend/services/docs-service only ever mounted
-- retention.js. This migration does not touch those tables' shape or their RLS (RLS was
-- already enabled on every one with no direct policies, same as doc_retention_rules and
-- doc_legal_holds -- all access goes through SECURITY DEFINER functions, which is the
-- existing convention in this schema, not a gap this migration needs to close).
--
-- What was found already live, with zero wiring, and is now exposed by sign.js/versions.js:
--   * The entire e-signature RPC surface: sign_create, sign_update, sign_send, sign_list,
--     sign_get, sign_cancel, sign_remind, sign_set_verification, sign_verification_list,
--     sign_template_save, sign_template_delete, sign_audit. (The token-based signer portal
--     -- sign_open/sign_submit/sign_decline/sign_verify_send/check/state -- is
--     unauthenticated by design and stays out of scope: it would need public routes
--     outside this service's tenant/auth middleware, which is a bigger call than "wire up
--     an existing function" and belongs to a separate decision.)
--   * The version-approval RPC surface: version_approval_start, version_approval_decide,
--     version_approval_cancel, version_approval_get.
--   * The generic upload RPCs (upload_start, upload_finish) which, given an existing
--     document_id, are what actually creates a new docs.versions row and bumps
--     documents.version -- "create a new version" needed no new SQL at all, just a route.
--
-- What was genuinely missing at the SQL layer, and what this migration adds:
--   1. docs.version_list(p_tenant, p_document) -- a plain, ordered read of a document's
--      version history. The versions table already has a direct SELECT policy
--      (versions_read) for an authenticated member who can see the document, so this
--      could have been a direct table query from the route; it is a function instead to
--      match every other list endpoint in this schema (legal_hold_list, sign_list, ...)
--      and to keep the “document was not found” check (docs.visible_document) in one
--      place instead of duplicated in JS.
--   2. docs.sign_record_signature(p_tenant, p_request, p_signer, p_reference, p_hash) --
--      lets an owner/admin/accountant record that a signer's signature happened outside
--      this app (a scanned wet-ink copy, a notarised document, a verbal confirmation taken
--      down by staff) and advance the signing order the same way docs.sign_submit's real
--      portal flow does. This is deliberately NOT cryptographic proof and does not touch
--      sign_fields or attempt to assemble a final signed PDF -- it only records who, when,
--      and how, same spirit as this wave's instructions ("recording that a signature
--      happened and its metadata/hash, not a live signature pad or a DocuSign
--      integration"). The reference text and an optional sha256 hash are written into
--      docs.sign_events.detail, the same event table every other sign_* action already
--      logs to -- no new column needed.

create or replace function docs.version_list(p_tenant uuid, p_document uuid)
 returns json
 language plpgsql
 stable
 security definer
 set search_path to ''
as $function$
declare v_doc docs.documents := docs.visible_document(p_tenant, p_document);
begin
  return (select coalesce(json_agg(json_build_object(
      'id', v.id, 'version', v.version, 'name', v.name, 'mime_type', v.mime_type,
      'size_bytes', v.size_bytes, 'sha256', v.sha256, 'note', v.note,
      'uploaded_by', v.uploaded_by, 'created_at', v.created_at,
      'is_current', v.version = v_doc.version
    ) order by v.version desc), '[]'::json)
    from docs.versions v where v.document_id = p_document and v.tenant_id = p_tenant);
end;
$function$;

create or replace function docs.sign_record_signature(p_tenant uuid, p_request uuid, p_signer uuid, p_reference text, p_hash text)
 returns json
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_request docs.sign_requests := docs.sign_locked(p_tenant, p_request);
  v_signer docs.sign_signers;
  v_done boolean;
  v_next int;
  v_detail text;
begin
  /*genome-track*/ begin perform platform.track('docs.sign_record_signature', p_tenant); exception when others then null; end; /*genome-track-end*/
  if v_request.status <> 'sent' then
    raise exception 'This request is not waiting for signatures';
  end if;
  if v_request.expires_at is not null and v_request.expires_at < now() then
    raise exception 'This signing request has expired';
  end if;

  select * into v_signer from docs.sign_signers where id = p_signer and request_id = p_request for update;
  if not found then
    raise exception 'That signer was not found';
  end if;
  if v_signer.status = 'signed' then
    raise exception '% has already signed', v_signer.name;
  end if;
  if v_signer.status <> 'ready' then
    raise exception 'It is not % turn to sign yet', v_signer.name;
  end if;

  if length(btrim(coalesce(p_reference, ''))) = 0 then
    raise exception 'Say how this signature was captured (for example, a scanned wet-ink copy or a verbal confirmation)';
  end if;
  if p_hash is not null and p_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'The hash must be a 64-character SHA-256 in hex';
  end if;

  update docs.sign_signers set status = 'signed', signed_at = now(), signature_kind = 'recorded'
  where id = v_signer.id;

  v_detail := v_signer.name || ' recorded as signed: ' || left(btrim(p_reference), 300) ||
    case when p_hash is not null then ' (hash ' || left(p_hash, 16) || E'…)' else '' end;
  perform docs.sign_event(v_request, v_signer.id, 'signed', v_detail);

  v_done := not exists (select 1 from docs.sign_signers where request_id = v_request.id and status <> 'signed');
  if v_done then
    update docs.sign_requests set status = 'completed', completed_at = now(), updated_at = now()
    where id = v_request.id returning * into v_request;
    perform docs.sign_event(v_request, null, 'completed', 'Everyone has signed');
  elsif v_request.sequential then
    select min(position) into v_next from docs.sign_signers where request_id = v_request.id and status = 'waiting';
    update docs.sign_signers set status = 'ready' where request_id = v_request.id and position = v_next;
  end if;

  return json_build_object('completed', v_done, 'signer_id', v_signer.id, 'request_id', v_request.id);
end;
$function$;
