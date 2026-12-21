-- 8760: Company sign-in rules now hold on every table, not just the ones that go through access.gate.
--
-- Gap found 2026-12-21: about 1,600 table rules check access.readable_tenants -> access.gate, which applies the
-- company's sign-in rules (two-step for admins or everyone, work hours, trusted devices, network, IP/SSO,
-- automatic holds). But ~450 tables in accounting, HR, projects, field, mfg, CRM, billing, chat, docs and others
-- also have a rule that only asks "is this person in the company?" through one of 48 small module helpers
-- (marketing.is_member, hr.is_member, ...). Table rules are OR'd, so on those tables an admin who had not
-- entered their two-step code (or someone outside work hours, on an unknown device, ...) could still read and
-- write straight from the database.
--
-- Fix: one cached check, access.signin_ok(tenant), added inside each helper next to its "user_id = auth.uid()"
-- (a guard in the shared function, not 450 table rules). It is the same test access.gate makes:
-- access.policy_block(tenant) is null, or the person has an open break-glass session for the company.
-- The answer is cached per company + person for the rest of the transaction (one request), so a table scan
-- calls access.policy_block once, not once per row.
--
-- Not covered here (follow-up): table rules that query public.tenant_members inline instead of using a helper.

create or replace function access.signin_ok(p_tenant uuid)
 returns boolean
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare v_uid uuid := (select auth.uid()); k text; v text; ok boolean;
begin
  -- no signed-in person: the helpers already refuse on their own user_id = auth.uid() test
  if p_tenant is null or v_uid is null then return true; end if;
  -- keyed by company, person and two-step level, so a claim swap inside one transaction never reuses a stale answer
  k := 'erpjoy_signin.t' || replace(p_tenant::text, '-', '') || 'u' || replace(v_uid::text, '-', '')
       || coalesce((select auth.jwt()) ->> 'aal', 'aal1');
  v := current_setting(k, true);
  if v = '1' then return true; elsif v = '0' then return false; end if;
  ok := access.policy_block(p_tenant) is null
     or exists (select 1 from access.break_glass b
                 where b.tenant_id = p_tenant and b.user_id = v_uid and b.closed_at is null and b.ends_at > now());
  perform set_config(k, case when ok then '1' else '0' end, true);
  return ok;
end $function$;

revoke all on function access.signin_ok(uuid) from public, anon;
grant execute on function access.signin_ok(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------------------------------------------
-- The 48 helpers, unchanged except for "AND access.signin_ok(<alias>.tenant_id)" after the user_id = auth.uid() test.

CREATE OR REPLACE FUNCTION access.restricted_tenants(p_key text)
 RETURNS TABLE(t uuid, s text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT m.tenant_id,
    (SELECT g.scope FROM access.grants(m.tenant_id, m.user_id) g
      WHERE g.effect = 'allow' AND g.source NOT LIKE 'base role:%' AND access.matches(g.perm_key, p_key)
      ORDER BY array_position(ARRAY['group', 'company', 'branch', 'team', 'own'], g.scope) LIMIT 1)
  FROM public.tenant_members m
  WHERE m.user_id = (SELECT auth.uid()) AND access.signin_ok(m.tenant_id) AND m.role NOT IN ('owner', 'admin')
    AND EXISTS (SELECT 1 FROM access.grants(m.tenant_id, m.user_id) g
                WHERE g.effect = 'allow' AND g.source NOT LIKE 'base role:%' AND access.matches(g.perm_key, p_key))
    AND NOT EXISTS (SELECT 1 FROM access.grants(m.tenant_id, m.user_id) g
                WHERE g.effect = 'allow' AND g.source NOT LIKE 'base role:%' AND access.matches(g.perm_key, p_key) AND g.scope IN ('company', 'group'));
$function$;

CREATE OR REPLACE FUNCTION accounting.ar_is_member(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;

CREATE OR REPLACE FUNCTION accounting.audit_hr_tenants(p_pay boolean)
 RETURNS SETOF uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT m.tenant_id FROM public.tenant_members m
  WHERE m.user_id = auth.uid() AND access.signin_ok(m.tenant_id) AND accounting.audit_sees_hr(m.tenant_id, p_pay);
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_can_delete_file(p_name text)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members tm
    WHERE tm.tenant_id = accounting.bill_capture_uuid((storage.foldername(p_name))[1])
      AND tm.user_id = auth.uid() AND access.signin_ok(tm.tenant_id) AND tm.role IN ('owner', 'admin'));
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_can_read_file(p_name text)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members tm
    WHERE tm.tenant_id = accounting.bill_capture_uuid((storage.foldername(p_name))[1]) AND tm.user_id = auth.uid() AND access.signin_ok(tm.tenant_id));
$function$;

CREATE OR REPLACE FUNCTION accounting.bill_capture_can_upload_file(p_name text)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce(array_length(storage.foldername(p_name), 1), 0) = 1
    AND EXISTS (SELECT 1 FROM public.tenant_members tm
      WHERE tm.tenant_id = accounting.bill_capture_uuid((storage.foldername(p_name))[1])
        AND tm.user_id = auth.uid() AND access.signin_ok(tm.tenant_id) AND tm.role <> 'viewer')
    AND (SELECT coalesce(sum(coalesce((o.metadata->>'size')::bigint, 0)), 0) FROM storage.objects o
      WHERE o.bucket_id = 'bill-inbox' AND o.name LIKE (storage.foldername(p_name))[1] || '/%') < 1073741824;
$function$;

CREATE OR REPLACE FUNCTION accounting.can_manage_document_logo(p_name text)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE folders text[] := storage.foldername(p_name); v_tenant uuid;
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 1 THEN RETURN false; END IF;
  BEGIN v_tenant := folders[1]::uuid; EXCEPTION WHEN others THEN RETURN false; END;
  RETURN EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = v_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id) AND role IN ('owner', 'admin'));
END $function$;

CREATE OR REPLACE FUNCTION accounting.can_use_petty_cash_file(p_name text)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE folders text[] := storage.foldername(p_name); v_tenant uuid;
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 1 THEN RETURN false; END IF;
  BEGIN v_tenant := folders[1]::uuid; EXCEPTION WHEN others THEN RETURN false; END;
  RETURN EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = v_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id) AND role <> 'viewer');
END $function$;

CREATE OR REPLACE FUNCTION accounting.contract_import_file_ok(p_name text)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  select coalesce((
    select exists (
      select 1 from accounting.contract_imports i
      join public.tenant_members m on m.tenant_id = i.tenant_id and m.user_id = auth.uid() AND access.signin_ok(m.tenant_id)
      where i.tenant_id::text = split_part(p_name, '/', 1) and i.id::text = split_part(p_name, '/', 2)
    )
    where p_name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}/[^/]{1,240}$'
  ), false);
$function$;

CREATE OR REPLACE FUNCTION accounting.is_member_of(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;

CREATE OR REPLACE FUNCTION accounting.rebate_is_member(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;

CREATE OR REPLACE FUNCTION billing.is_member(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;

CREATE OR REPLACE FUNCTION brain.is_member(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;

CREATE OR REPLACE FUNCTION chat.email_attachment_can_read(p_name text)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM chat.email_attachments a JOIN public.tenant_members tm ON tm.tenant_id = a.tenant_id
    WHERE a.storage_path = p_name AND tm.user_id = auth.uid() AND access.signin_ok(tm.tenant_id));
$function$;

CREATE OR REPLACE FUNCTION chat.is_member(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;

CREATE OR REPLACE FUNCTION commerce.can_manage_media(p_name text)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM public.tenant_members m
    WHERE m.user_id = auth.uid() AND access.signin_ok(m.tenant_id) AND m.role <> 'viewer'
      AND m.tenant_id::text = split_part(p_name, '/', 1)
  );
$function$;

CREATE OR REPLACE FUNCTION commerce.ir_can_file(p_name text, p_write boolean)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE f text[] := storage.foldername(p_name); v_tenant uuid; v_record uuid; r text;
BEGIN
  IF coalesce(array_length(f, 1), 0) <> 2 THEN RETURN false; END IF;
  BEGIN v_tenant := f[1]::uuid; v_record := f[2]::uuid; EXCEPTION WHEN others THEN RETURN false; END;
  SELECT role INTO r FROM public.tenant_members WHERE tenant_id = v_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id);
  IF r IS NULL OR (p_write AND r = 'viewer') THEN RETURN false; END IF;
  RETURN EXISTS (SELECT 1 FROM commerce.ir_records WHERE id = v_record AND tenant_id = v_tenant);
END $function$;

CREATE OR REPLACE FUNCTION discuss.in_tenant(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;

CREATE OR REPLACE FUNCTION discuss.is_member_of(p_channel uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM discuss.members m
    JOIN public.tenant_members tm ON tm.tenant_id = m.tenant_id AND tm.user_id = m.user_id
    WHERE m.channel_id = p_channel AND m.user_id = auth.uid() AND access.signin_ok(m.tenant_id));
$function$;

CREATE OR REPLACE FUNCTION docs.can_edit(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members
    WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id) AND role IN ('owner', 'admin', 'accountant'));
$function$;

CREATE OR REPLACE FUNCTION docs.is_member(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;

CREATE OR REPLACE FUNCTION docs.roles_allow(p_tenant uuid, p_roles text[])
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce((SELECT m.role = 'owner' OR m.role = 'admin' OR cardinality(coalesce(p_roles, '{}'::text[])) = 0 OR m.role = ANY (p_roles)
    FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND access.signin_ok(m.tenant_id)), false);
$function$;

CREATE OR REPLACE FUNCTION grc.can_use_vendor_file(p_name text, p_write boolean)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE folders TEXT[] := storage.foldername(p_name); v_tenant UUID;
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 1 THEN RETURN false; END IF;
  BEGIN v_tenant := folders[1]::uuid; EXCEPTION WHEN others THEN RETURN false; END;
  RETURN EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = v_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id) AND (NOT p_write OR role <> 'viewer'));
END $function$;

CREATE OR REPLACE FUNCTION grc.coi_visible(p_tenant uuid, p_owner uuid, p_employee uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id))
    AND (grc.coi_is_me(p_tenant, p_owner, p_employee) OR grc.coi_manager(p_tenant));
$function$;

CREATE OR REPLACE FUNCTION grc.incident_visible(p_tenant uuid, p_reported_by uuid, p_owner uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id))
    AND (p_reported_by IS NOT DISTINCT FROM auth.uid() OR p_owner IS NOT DISTINCT FROM auth.uid() OR grc.incident_manager(p_tenant));
$function$;

CREATE OR REPLACE FUNCTION grc.is_manager(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members
    WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id) AND role IN ('owner', 'admin'));
$function$;

CREATE OR REPLACE FUNCTION grc.is_member(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;

CREATE OR REPLACE FUNCTION hr.can_read_document_file(p_name text)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  folders TEXT[] := storage.foldername(p_name);
  v_tenant UUID := hr.uuid_or_null(folders[1]);
  v_employee UUID := hr.uuid_or_null(folders[2]);
BEGIN
  IF v_tenant IS NULL THEN
    RETURN false;
  END IF;
  RETURN hr.is_manager(v_tenant) OR (v_employee IS NOT NULL AND EXISTS (
    SELECT 1 FROM hr.employees e
    JOIN public.tenant_members tm ON tm.tenant_id = e.tenant_id AND tm.user_id = e.user_id
    WHERE e.id = v_employee AND e.tenant_id = v_tenant AND e.user_id = auth.uid() AND access.signin_ok(e.tenant_id)));
END;
$function$;

CREATE OR REPLACE FUNCTION hr.can_run_payroll(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT hr.is_manager(p_tenant) OR EXISTS (
    SELECT 1 FROM public.tenant_members m JOIN hr.settings s ON s.tenant_id = m.tenant_id
    WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND access.signin_ok(m.tenant_id) AND m.role = 'accountant' AND s.accountants_run_payroll);
$function$;

CREATE OR REPLACE FUNCTION hr.handles_expenses(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members
    WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id) AND role IN ('owner', 'admin', 'accountant'));
$function$;

CREATE OR REPLACE FUNCTION hr.is_manager(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members
    WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id) AND role IN ('owner', 'admin'));
$function$;

CREATE OR REPLACE FUNCTION hr.is_member(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;

CREATE OR REPLACE FUNCTION hr.my_expense_tenant_ids()
 RETURNS SETOF uuid LANGUAGE sql STABLE SECURITY DEFINER ROWS 5 SET search_path TO ''
AS $function$
  SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND access.signin_ok(tenant_id) AND role IN ('owner', 'admin', 'accountant');
$function$;

CREATE OR REPLACE FUNCTION hr.my_manager_tenant_ids()
 RETURNS SETOF uuid LANGUAGE sql STABLE SECURITY DEFINER ROWS 5 SET search_path TO ''
AS $function$
  SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND access.signin_ok(tenant_id) AND role IN ('owner', 'admin');
$function$;

CREATE OR REPLACE FUNCTION hr.my_payroll_tenant_ids()
 RETURNS SETOF uuid LANGUAGE sql STABLE SECURITY DEFINER ROWS 5 SET search_path TO ''
AS $function$
  SELECT m.tenant_id FROM public.tenant_members m
  WHERE m.user_id = auth.uid() AND access.signin_ok(m.tenant_id) AND (m.role IN ('owner', 'admin') OR (m.role = 'accountant' AND EXISTS (
    SELECT 1 FROM hr.settings s WHERE s.tenant_id = m.tenant_id AND s.accountants_run_payroll)));
$function$;

CREATE OR REPLACE FUNCTION hr.my_tenant_ids()
 RETURNS SETOF uuid LANGUAGE sql STABLE SECURITY DEFINER ROWS 5 SET search_path TO ''
AS $function$
  SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND access.signin_ok(tenant_id);
$function$;

CREATE OR REPLACE FUNCTION hr.my_visible_employees()
 RETURNS TABLE(tenant_id uuid, id uuid) LANGUAGE sql STABLE SECURITY DEFINER ROWS 10 SET search_path TO ''
AS $function$
  SELECT v.tenant_id, v.id FROM (
    SELECT e.tenant_id, e.id FROM hr.employees e WHERE e.user_id = auth.uid()
    UNION
    SELECT e.tenant_id, e.id FROM hr.employees e JOIN hr.employees m ON m.id = e.manager_id WHERE m.user_id = auth.uid()
  ) v
  WHERE v.tenant_id IN (SELECT tm.tenant_id FROM public.tenant_members tm WHERE tm.user_id = auth.uid() AND access.signin_ok(tm.tenant_id));
$function$;

CREATE OR REPLACE FUNCTION hr.pc_visible_employees(p_tenant uuid)
 RETURNS SETOF uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT e.id FROM hr.employees e
  WHERE e.tenant_id = p_tenant
    AND EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id))
    AND (hr.oo_is_hr(p_tenant) OR e.user_id = auth.uid()
         OR e.manager_id IN (SELECT m.id FROM hr.employees m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()));
$function$;

CREATE OR REPLACE FUNCTION hr.req_can_see(p_tenant uuid, r hr.job_requisitions)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id))
    AND r.tenant_id = p_tenant
    AND (hr.oo_is_hr(p_tenant) OR auth.uid() IN (r.requested_by, r.approver_id, r.hiring_manager_id));
$function$;

CREATE OR REPLACE FUNCTION iot.is_member(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = (SELECT auth.uid()) AND access.signin_ok(m.tenant_id));
$function$;

CREATE OR REPLACE FUNCTION marketing.is_member(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;

CREATE OR REPLACE FUNCTION projects.is_manager(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members
    WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id) AND role IN ('owner', 'admin'));
$function$;

CREATE OR REPLACE FUNCTION projects.is_member(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;

CREATE OR REPLACE FUNCTION social.is_member(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;

CREATE OR REPLACE FUNCTION spend.can_use_receipt_file(p_name text)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_tenant uuid;
BEGIN
  BEGIN v_tenant := split_part(p_name, '/', 1)::uuid; EXCEPTION WHEN others THEN RETURN false; END;
  RETURN EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = v_tenant AND m.user_id = auth.uid() AND access.signin_ok(m.tenant_id) AND m.role IN ('owner', 'admin', 'accountant'))
      OR hr.handles_expenses(v_tenant);
END;
$function$;

CREATE OR REPLACE FUNCTION workforce.can_bill(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members
    WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id) AND role IN ('owner', 'admin', 'accountant'));
$function$;

CREATE OR REPLACE FUNCTION workforce.can_manage(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members
    WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id) AND role IN ('owner', 'admin'));
$function$;

CREATE OR REPLACE FUNCTION workforce.is_member(p_tenant uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid() AND access.signin_ok(tenant_id));
$function$;
