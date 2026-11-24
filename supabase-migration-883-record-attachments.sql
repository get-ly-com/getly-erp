-- 883: File attachments on core records, through one shared <Attachments recordType recordId /> component.
-- Record types: customer, vendor (supplier), deal (CRM), quote (CRM), purchase_order, item (inventory), bill.
-- The invoice page is not wired here (accounting/invoice/[id].tsx belongs to builder 870); 'invoice' can be added to
-- the type list later with one more branch in core.attachment_record_tenant.
--
-- Files live in the private 'record-files' bucket at '<tenant>/<record type>/<record id>/<uuid>-<file name>'.
-- One row per file in core.attachments. The table is read and written only through the functions below; RLS is on
-- and the table is not granted to anyone.
--
-- Who can do what (reusing the checks the record tables already use):
--   read   = a member of the company who can read the record itself: the module's view permission through Access
--            (access.readable_tenants('<module>.view'), the same as each table's access_view policy) and, for deals,
--            the owner scope of the access_own policy (access.restricted_tenants / access.visible_owners on crm.view).
--   add    = read, plus not a viewer and Access does not deny '<module>.edit' (the tenant_writes rule).
--   delete = add, plus the person who uploaded the file, an owner or admin, or someone Access lets '<module>.delete'.
-- Limits, the same as the other private buckets: 10 MB a file, 1 GB per company in this bucket (bill inbox, discuss
-- and field photos use the same 1 GB per company), 50 files per record, and only safe document and image types
-- (no HTML, SVG, scripts or archives).
-- Storage policies: read a file only if you can read its record; upload only into a record folder you can add to;
-- delete a stored file only once its row is gone (the delete RPC removes the row and returns the path for the app to
-- remove), so a linked file can't be removed behind the list's back.

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('record-files', 'record-files', false, 10485760, ARRAY[
  'application/pdf', 'image/jpeg', 'image/png', 'image/webp', 'image/gif', 'image/heic',
  'text/plain', 'text/csv',
  'application/msword', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'application/vnd.ms-excel', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'application/vnd.ms-powerpoint', 'application/vnd.openxmlformats-officedocument.presentationml.presentation'])
ON CONFLICT (id) DO NOTHING;

CREATE TABLE IF NOT EXISTS core.attachments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  record_type text NOT NULL CHECK (record_type IN ('customer', 'vendor', 'deal', 'quote', 'purchase_order', 'item', 'bill')),
  record_id uuid NOT NULL,
  file_name text NOT NULL CHECK (length(btrim(file_name)) BETWEEN 1 AND 200),
  storage_path text NOT NULL UNIQUE CHECK (length(storage_path) <= 500),
  size_bytes bigint NOT NULL CHECK (size_bytes > 0 AND size_bytes <= 10485760),
  mime_type text NOT NULL CHECK (length(mime_type) <= 120),
  uploaded_by uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_core_attachments_record ON core.attachments (tenant_id, record_type, record_id);
CREATE INDEX IF NOT EXISTS idx_core_attachments_uploaded_by ON core.attachments (uploaded_by);
ALTER TABLE core.attachments ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON core.attachments FROM public, anon, authenticated;

-- Helpers ---------------------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION core.attachment_uuid(p_value text)
RETURNS uuid LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN p_value ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN p_value::uuid END;
$$;

CREATE OR REPLACE FUNCTION core.attachment_module(p_type text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_type
    WHEN 'customer' THEN 'accounting' WHEN 'vendor' THEN 'accounting' WHEN 'purchase_order' THEN 'accounting'
    WHEN 'bill' THEN 'accounting' WHEN 'deal' THEN 'crm' WHEN 'quote' THEN 'crm' WHEN 'item' THEN 'inventory' END;
$$;

CREATE OR REPLACE FUNCTION core.attachment_mime_ok(p_mime text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT coalesce(p_mime IN (
    'application/pdf', 'image/jpeg', 'image/png', 'image/webp', 'image/gif', 'image/heic', 'text/plain', 'text/csv',
    'application/msword', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'application/vnd.ms-excel', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'application/vnd.ms-powerpoint', 'application/vnd.openxmlformats-officedocument.presentationml.presentation'), false);
$$;

-- Bytes this company holds in the bucket, including files not yet added to a record
CREATE OR REPLACE FUNCTION core.attachment_space_used(p_tenant uuid)
RETURNS bigint LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(sum(coalesce((metadata->>'size')::bigint, 0)), 0)::bigint FROM storage.objects
  WHERE bucket_id = 'record-files' AND name LIKE p_tenant::text || '/%';
$$;

-- The company the record belongs to, or null if there is no such record
CREATE OR REPLACE FUNCTION core.attachment_record_tenant(p_type text, p_id uuid)
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE p_type
    WHEN 'customer' THEN (SELECT tenant_id FROM accounting.customers WHERE id = p_id)
    WHEN 'vendor' THEN (SELECT tenant_id FROM accounting.vendors WHERE id = p_id)
    WHEN 'deal' THEN (SELECT tenant_id FROM crm.deals WHERE id = p_id)
    WHEN 'quote' THEN (SELECT tenant_id FROM crm.quotes WHERE id = p_id)
    WHEN 'purchase_order' THEN (SELECT tenant_id FROM accounting.purchase_orders WHERE id = p_id)
    WHEN 'item' THEN (SELECT tenant_id FROM inventory.items WHERE id = p_id)
    WHEN 'bill' THEN (SELECT tenant_id FROM accounting.bills WHERE id = p_id)
  END;
$$;

-- Can the caller read this record? Same rules as the record table's RLS (tenant_rows + access_view + access_own).
CREATE OR REPLACE FUNCTION core.attachment_can_read(p_tenant uuid, p_type text, p_id uuid)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_module text := core.attachment_module(p_type);
  v_owner uuid;
BEGIN
  IF p_tenant IS NULL OR p_id IS NULL OR v_module IS NULL OR auth.uid() IS NULL THEN RETURN false; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid()) THEN
    RETURN false;
  END IF;
  IF core.attachment_record_tenant(p_type, p_id) IS DISTINCT FROM p_tenant THEN RETURN false; END IF;
  IF p_tenant NOT IN (SELECT access.readable_tenants(v_module || '.view')) THEN RETURN false; END IF;
  IF p_type = 'deal' THEN
    SELECT owner_id INTO v_owner FROM crm.deals WHERE id = p_id;
    IF p_tenant IN (SELECT rt.t FROM access.restricted_tenants('crm.view') rt)
       AND v_owner IS DISTINCT FROM auth.uid()
       AND NOT EXISTS (SELECT 1 FROM access.visible_owners('crm.view') vo WHERE vo.t = p_tenant AND vo.u = v_owner) THEN
      RETURN false;
    END IF;
  END IF;
  RETURN true;
END;
$$;

-- Can the caller add files to this record? Read, not a viewer, and Access doesn't deny the module's edit permission.
CREATE OR REPLACE FUNCTION core.attachment_can_add(p_tenant uuid, p_type text, p_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT core.attachment_can_read(p_tenant, p_type, p_id)
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = auth.uid() AND m.role <> 'viewer')
    AND access.gate(p_tenant, core.attachment_module(p_type) || '.edit') <> 'deny';
$$;

CREATE OR REPLACE FUNCTION core.attachment_can_delete(a core.attachments)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT core.attachment_can_add(a.tenant_id, a.record_type, a.record_id)
    AND (a.uploaded_by = auth.uid()
      OR EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = a.tenant_id AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin'))
      OR access.gate(a.tenant_id, core.attachment_module(a.record_type) || '.delete') = 'allow');
$$;

CREATE OR REPLACE FUNCTION core.attachment_person(p_user uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), nullif(btrim(u.raw_user_meta_data->>'name'), ''), u.email)
  FROM auth.users u WHERE u.id = p_user;
$$;

-- Storage checks. The path must be exactly '<tenant>/<type>/<record>/<file>'.
CREATE OR REPLACE FUNCTION core.attachment_can_read_file(p_name text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  folders text[] := storage.foldername(p_name);
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 3 THEN RETURN false; END IF;
  RETURN core.attachment_can_read(core.attachment_uuid(folders[1]), folders[2], core.attachment_uuid(folders[3]));
END;
$$;

CREATE OR REPLACE FUNCTION core.attachment_can_upload_file(p_name text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  folders text[] := storage.foldername(p_name);
  v_tenant uuid := core.attachment_uuid(folders[1]);
  v_record uuid := core.attachment_uuid(folders[3]);
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 3 OR v_tenant IS NULL OR v_record IS NULL THEN RETURN false; END IF;
  RETURN core.attachment_can_add(v_tenant, folders[2], v_record)
    AND core.attachment_space_used(v_tenant) < 1073741824
    AND (SELECT count(*) FROM core.attachments a WHERE a.tenant_id = v_tenant AND a.record_type = folders[2] AND a.record_id = v_record) < 50;
END;
$$;

-- A stored file can be removed only once no attachment row points to it (left-over uploads and files whose row the
-- delete RPC just removed), by someone who can add files to that record.
CREATE OR REPLACE FUNCTION core.attachment_can_delete_file(p_name text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  folders text[] := storage.foldername(p_name);
BEGIN
  IF coalesce(array_length(folders, 1), 0) <> 3 THEN RETURN false; END IF;
  RETURN NOT EXISTS (SELECT 1 FROM core.attachments a WHERE a.storage_path = p_name)
    AND core.attachment_can_add(core.attachment_uuid(folders[1]), folders[2], core.attachment_uuid(folders[3]));
END;
$$;

DROP POLICY IF EXISTS record_files_read ON storage.objects;
DROP POLICY IF EXISTS record_files_upload ON storage.objects;
DROP POLICY IF EXISTS record_files_delete ON storage.objects;
CREATE POLICY record_files_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'record-files' AND core.attachment_can_read_file(name));
CREATE POLICY record_files_upload ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'record-files' AND core.attachment_can_upload_file(name));
CREATE POLICY record_files_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'record-files' AND core.attachment_can_delete_file(name));

-- RPCs ------------------------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION core.attachments_list(p_tenant uuid, p_type text, p_record uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT core.attachment_can_read(p_tenant, p_type, p_record) THEN
    RAISE EXCEPTION 'You can''t see this record' USING ERRCODE = '42501';
  END IF;
  RETURN json_build_object(
    'files', (SELECT coalesce(json_agg(json_build_object(
        'id', a.id, 'file_name', a.file_name, 'storage_path', a.storage_path, 'size_bytes', a.size_bytes,
        'mime_type', a.mime_type, 'uploaded_by', a.uploaded_by, 'uploader', core.attachment_person(a.uploaded_by),
        'created_at', a.created_at, 'can_delete', core.attachment_can_delete(a)) ORDER BY a.created_at DESC), '[]'::json)
      FROM core.attachments a WHERE a.tenant_id = p_tenant AND a.record_type = p_type AND a.record_id = p_record),
    'can_add', core.attachment_can_add(p_tenant, p_type, p_record),
    'max_bytes', 10485760,
    'max_files', 50,
    'space_used', core.attachment_space_used(p_tenant),
    'space_limit', 1073741824);
END;
$$;

-- Records a file already uploaded to the bucket. Size and type come from the stored file, not the browser.
CREATE OR REPLACE FUNCTION core.attachment_add(p_tenant uuid, p_type text, p_record uuid, p_path text, p_name text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_name text := left(btrim(coalesce(p_name, '')), 200);
  v_prefix text := p_tenant::text || '/' || coalesce(p_type, '') || '/' || p_record::text || '/';
  v_meta jsonb;
  v_size bigint;
  v_mime text;
  v_id uuid;
BEGIN
  IF NOT core.attachment_can_add(p_tenant, p_type, p_record) THEN
    RAISE EXCEPTION 'You can''t add files to this record' USING ERRCODE = '42501';
  END IF;
  IF p_path IS NULL OR length(p_path) > 500 OR left(p_path, length(v_prefix)) <> v_prefix
      OR length(p_path) = length(v_prefix) OR position('/' IN substr(p_path, length(v_prefix) + 1)) > 0 THEN
    RAISE EXCEPTION 'The file isn''t in the right place';
  END IF;
  IF v_name = '' THEN v_name := 'File'; END IF;
  IF EXISTS (SELECT 1 FROM core.attachments WHERE storage_path = p_path) THEN
    RAISE EXCEPTION 'This file is already attached';
  END IF;
  IF (SELECT count(*) FROM core.attachments WHERE tenant_id = p_tenant AND record_type = p_type AND record_id = p_record) >= 50 THEN
    RAISE EXCEPTION 'A record can have up to 50 files. Delete one to add another.';
  END IF;

  SELECT o.metadata INTO v_meta FROM storage.objects o WHERE o.bucket_id = 'record-files' AND o.name = p_path;
  IF NOT FOUND THEN RAISE EXCEPTION 'The file wasn''t uploaded. Please try again.'; END IF;
  v_size := (v_meta->>'size')::bigint;
  v_mime := v_meta->>'mimetype';
  IF v_size IS NULL OR v_size <= 0 OR v_size > 10485760 THEN RAISE EXCEPTION 'Files can be up to 10 MB'; END IF;
  IF NOT core.attachment_mime_ok(v_mime) THEN
    RAISE EXCEPTION 'Upload a PDF, image, text, CSV, Word, Excel or PowerPoint file';
  END IF;
  IF core.attachment_space_used(p_tenant) > 1073741824 THEN
    RAISE EXCEPTION 'Your company has used its 1 GB of space for attached files. Delete some to add more.';
  END IF;

  INSERT INTO core.attachments (tenant_id, record_type, record_id, file_name, storage_path, size_bytes, mime_type, uploaded_by)
  VALUES (p_tenant, p_type, p_record, v_name, p_path, v_size, v_mime, auth.uid())
  RETURNING id INTO v_id;
  RETURN json_build_object('id', v_id, 'file_name', v_name, 'size_bytes', v_size, 'mime_type', v_mime);
END;
$$;

-- Removes the row and returns the path; the app then removes the stored file (allowed once the row is gone).
CREATE OR REPLACE FUNCTION core.attachment_delete(p_tenant uuid, p_id uuid)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  a core.attachments;
BEGIN
  SELECT * INTO a FROM core.attachments WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR NOT core.attachment_can_read(a.tenant_id, a.record_type, a.record_id) THEN
    RAISE EXCEPTION 'File not found';
  END IF;
  IF NOT core.attachment_can_delete(a) THEN
    RAISE EXCEPTION 'Only the person who added this file, or an owner or admin, can delete it' USING ERRCODE = '42501';
  END IF;
  DELETE FROM core.attachments WHERE id = a.id;
  RETURN json_build_object('deleted', true, 'storage_path', a.storage_path);
END;
$$;

-- Grants ----------------------------------------------------------------------------------------------------------------

REVOKE ALL ON FUNCTION core.attachment_uuid(text), core.attachment_module(text), core.attachment_mime_ok(text),
  core.attachment_space_used(uuid), core.attachment_record_tenant(text, uuid), core.attachment_can_read(uuid, text, uuid),
  core.attachment_can_add(uuid, text, uuid), core.attachment_can_delete(core.attachments), core.attachment_person(uuid)
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION core.attachment_can_read_file(text), core.attachment_can_upload_file(text), core.attachment_can_delete_file(text),
  core.attachments_list(uuid, text, uuid), core.attachment_add(uuid, text, uuid, text, text), core.attachment_delete(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION core.attachment_can_read_file(text), core.attachment_can_upload_file(text), core.attachment_can_delete_file(text),
  core.attachments_list(uuid, text, uuid), core.attachment_add(uuid, text, uuid, text, text), core.attachment_delete(uuid, uuid)
  TO authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
