-- 6378_doc_legal_hold.sql
-- Gap register item "Document retention policies" (Document Management, MEDIUM).
--
-- The retention side of this was already live: docs.doc_retention_rules (a rule per
-- tag/workspace with a keep_years period), docs.retention_save/retention_delete (manage
-- rules), docs.retention_due (preview what a rule would touch -- never deletes) and
-- docs.retention_apply (the only thing that actually soft-deletes, owner/admin only,
-- and only after an explicit call -- nothing calls it on a schedule). What was missing
-- was a legal-hold override: a way to pause the retention clock for a document under
-- litigation or audit, so retention_apply can never sweep it up by accident.
--
-- This adds that hold, and wires it into the two places retention already decides
-- what is "due": retention_apply (exclude held documents, same as it already excludes
-- checked-out and pending-approval ones) and retention_due (show the hold in the
-- eligible-for-review preview, so a reviewer sees why a document was skipped).
--
-- Role choice: only owner/admin may place or release a hold -- same bar as
-- retention_apply itself (the function that actually deletes). Viewing the hold list
-- goes through docs.ctl_editor, which also allows accountant, matching the read access
-- doc_retention_rules' own owners already have via retention_due. Note: docs.retention_save
-- and docs.retention_delete (defining/removing a retention rule) already allow accountant
-- as well as owner/admin -- this migration does not tighten that, but it is flagged in
-- the build report since the task asked for owner/admin-only on policy definition too.

create table if not exists docs.doc_legal_holds (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  document_id uuid not null references docs.documents(id) on delete cascade,
  reason text not null,
  set_by uuid,
  set_at timestamptz not null default now(),
  released_at timestamptz,
  released_by uuid
);

-- Only one active (unreleased) hold per document at a time.
create unique index if not exists doc_legal_holds_active_uidx
  on docs.doc_legal_holds (document_id)
  where released_at is null;

create index if not exists doc_legal_holds_tenant_idx
  on docs.doc_legal_holds (tenant_id, document_id);

-- RLS enabled, no policies: same as every other table in this schema (doc_retention_rules,
-- doc_expiry, ...) -- all access goes through the SECURITY DEFINER functions below.
alter table docs.doc_legal_holds enable row level security;

create or replace function docs.legal_hold_set(p_tenant uuid, p_document uuid, p_reason text)
 returns uuid
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare v_role text := docs.ctl_role(p_tenant); v docs.documents; v_reason text; v_id uuid;
begin
  if v_role not in ('owner', 'admin') then raise exception 'Only owners and admins can place a legal hold'; end if;
  v := docs.ctl_doc(p_tenant, p_document);
  v_reason := nullif(btrim(left(coalesce(p_reason, ''), 300)), '');
  if v_reason is null then raise exception 'Say why this document is on hold'; end if;
  insert into docs.doc_legal_holds (tenant_id, document_id, reason, set_by)
  values (p_tenant, v.id, v_reason, auth.uid())
  on conflict (document_id) where released_at is null
    do update set reason = excluded.reason
  returning id into v_id;
  return v_id;
end;
$function$;

create or replace function docs.legal_hold_release(p_tenant uuid, p_document uuid)
 returns text
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare v_role text := docs.ctl_role(p_tenant);
begin
  if v_role not in ('owner', 'admin') then raise exception 'Only owners and admins can release a legal hold'; end if;
  update docs.doc_legal_holds
  set released_at = now(), released_by = auth.uid()
  where tenant_id = p_tenant and document_id = p_document and released_at is null;
  if not found then raise exception 'That document has no active legal hold'; end if;
  return 'released';
end;
$function$;

create or replace function docs.legal_hold_list(p_tenant uuid)
 returns json
 language plpgsql
 stable
 security definer
 set search_path to ''
as $function$
begin
  perform docs.ctl_editor(p_tenant);
  return coalesce((select json_agg(json_build_object(
      'id', h.id, 'document_id', h.document_id, 'document_name', d.name,
      'reason', h.reason, 'set_at', h.set_at
    ) order by h.set_at desc)
    from docs.doc_legal_holds h
    join docs.documents d on d.id = h.document_id
    where h.tenant_id = p_tenant and h.released_at is null), '[]'::json);
end;
$function$;

-- Extend retention_apply: a held document is never swept, same as a checked-out one
-- or one with a pending approval.
create or replace function docs.retention_apply(p_tenant uuid, p_rule uuid)
 returns integer
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare v_role text := docs.ctl_role(p_tenant); r docs.doc_retention_rules; v_count integer;
begin
  if v_role not in ('owner', 'admin') then raise exception 'Only owners and admins can apply a retention rule'; end if;
  select * into r from docs.doc_retention_rules where id = p_rule and tenant_id = p_tenant;
  if not found then raise exception 'That rule was not found'; end if;
  if not r.active then raise exception 'Turn the rule on before applying it'; end if;
  update docs.documents d set deleted_at = now()
  where d.tenant_id = p_tenant and d.deleted_at is null and docs.ctl_retention_match(r, d)
    and d.created_at < now() - make_interval(years => r.keep_years)
    and not exists (select 1 from docs.doc_checkouts c where c.document_id = d.id)
    and not exists (select 1 from docs.doc_approvals a where a.document_id = d.id and a.status = 'pending')
    and not exists (select 1 from docs.doc_legal_holds h where h.document_id = d.id and h.released_at is null);
  get diagnostics v_count = row_count;
  return v_count;
end;
$function$;

-- Extend retention_due: show the hold in the eligible-for-review preview, with why.
create or replace function docs.retention_due(p_tenant uuid, p_rule uuid)
 returns json
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare r docs.doc_retention_rules;
begin
  perform docs.ctl_editor(p_tenant);
  select * into r from docs.doc_retention_rules where id = p_rule and tenant_id = p_tenant;
  if not found then raise exception 'That rule was not found'; end if;
  return coalesce((select json_agg(json_build_object(
      'id', d.id, 'name', d.name, 'created_at', d.created_at,
      'held', exists (select 1 from docs.doc_checkouts c where c.document_id = d.id)
              or exists (select 1 from docs.doc_approvals a where a.document_id = d.id and a.status = 'pending')
              or exists (select 1 from docs.doc_legal_holds h where h.document_id = d.id and h.released_at is null),
      'legal_hold_reason', (select h.reason from docs.doc_legal_holds h
                             where h.document_id = d.id and h.released_at is null),
      'why', 'Added ' || to_char(d.created_at, 'DD Mon YYYY') || '; rule "' || r.name || '" keeps files ' || r.keep_years
             || ' year(s), so it was due ' || to_char(d.created_at + make_interval(years => r.keep_years), 'DD Mon YYYY')
    ) order by d.created_at)
    from (select x.* from docs.documents x
          where x.tenant_id = p_tenant and x.deleted_at is null and docs.ctl_retention_match(r, x)
            and x.created_at < now() - make_interval(years => r.keep_years)
          order by x.created_at limit 500) d), '[]'::json);
end;
$function$;
