-- 832: Attachments on inbound email in the shared inbox (/saas/chat/email).
-- /api/inbound/email files the email (chat.email_receive), then asks chat.email_attachments_add for an upload
-- slot per attachment. The database decides what is kept: at most 10 attachments, 10 MB each, 25 MB per email,
-- no programs or scripts. Skipped ones are kept as a row with the reason, so the screen can say why.
-- Files go to the private 'email-attachments' bucket at '<tenant_id>/<message_id>/<uuid>-<file name>'. The path is
-- made here from the inbox token's company, so a token for one company can never write files for another.
-- The webhook may run with the anon key: anon may only create an object whose exact path is an open slot made in
-- the last 15 minutes (no read, no overwrite, no delete). Members of the company read files through short-lived
-- signed links. Additive only.

INSERT INTO storage.buckets (id, name, public, file_size_limit)
VALUES ('email-attachments', 'email-attachments', false, 10485760)
ON CONFLICT (id) DO NOTHING;

CREATE TABLE IF NOT EXISTS chat.email_attachments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  thread_id UUID NOT NULL REFERENCES chat.email_threads(id) ON DELETE CASCADE,
  message_id UUID NOT NULL REFERENCES chat.email_messages(id) ON DELETE CASCADE,
  file_name TEXT NOT NULL CHECK (length(file_name) BETWEEN 1 AND 200),
  mime_type TEXT,
  size_bytes BIGINT NOT NULL DEFAULT 0,
  storage_path TEXT UNIQUE CHECK (storage_path IS NULL OR length(storage_path) <= 500),
  skipped TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS email_attachments_message ON chat.email_attachments (message_id);
CREATE INDEX IF NOT EXISTS email_attachments_tenant ON chat.email_attachments (tenant_id, created_at);
ALTER TABLE chat.email_attachments ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON chat.email_attachments FROM anon, authenticated;

CREATE OR REPLACE FUNCTION chat.email_attachment_blocked(p_name TEXT, p_type TEXT)
RETURNS BOOLEAN LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT lower(coalesce(p_name, '')) ~ '\.(exe|com|bat|cmd|scr|pif|msi|msp|msc|cpl|dll|sys|drv|ocx|vbs|vbe|js|jse|jar|wsf|wsh|ws|ps1|psm1|psd1|sh|bash|csh|ksh|app|apk|dmg|pkg|deb|rpm|run|bin|lnk|reg|hta|inf|scf|gadget|application|iso|img|vhd|vhdx|appx|msix|elf|command|action|workflow)$'
      OR lower(coalesce(p_type, '')) IN ('application/x-msdownload', 'application/x-msdos-program', 'application/x-dosexec', 'application/x-executable',
        'application/x-sh', 'application/x-bat', 'application/x-msi', 'application/vnd.microsoft.portable-executable', 'application/java-archive',
        'application/x-apple-diskimage', 'application/vnd.android.package-archive', 'text/javascript', 'application/javascript', 'application/x-javascript');
$$;

-- Called by the webhook after chat.email_receive. p_files: [{ name, type, size }] with the real decoded size.
-- Returns [{ index, path }] for files to upload and [{ index, skipped }] for the rest.
CREATE OR REPLACE FUNCTION chat.email_attachments_add(p_token TEXT, p_message UUID, p_files JSONB)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE b chat.email_inboxes; m chat.email_messages; f JSONB; i INT := 0; kept INT := 0; total BIGINT := 0;
  v_name TEXT; v_type TEXT; v_size BIGINT; v_reason TEXT; v_path TEXT; out JSONB := '[]'::jsonb;
BEGIN
  IF p_token IS NULL OR length(p_token) < 32 THEN RETURN jsonb_build_object('ok', false, 'error', 'unknown inbox'); END IF;
  SELECT * INTO b FROM chat.email_inboxes WHERE token = p_token;
  IF b.tenant_id IS NULL THEN RETURN jsonb_build_object('ok', false, 'error', 'unknown inbox'); END IF;
  SELECT * INTO m FROM chat.email_messages WHERE id = p_message AND tenant_id = b.tenant_id AND kind = 'inbound';
  -- Only a message filed in the last 15 minutes, once
  IF m.id IS NULL OR m.created_at < now() - interval '15 minutes' THEN RETURN jsonb_build_object('ok', false, 'error', 'unknown message'); END IF;
  IF EXISTS (SELECT 1 FROM chat.email_attachments WHERE message_id = m.id) THEN RETURN jsonb_build_object('ok', false, 'error', 'already added'); END IF;
  IF jsonb_typeof(p_files) <> 'array' THEN RETURN jsonb_build_object('ok', true, 'files', '[]'::jsonb); END IF;

  FOR f IN SELECT value FROM jsonb_array_elements(p_files) LIMIT 50 LOOP
    v_name := coalesce(nullif(left(btrim(regexp_replace(coalesce(f ->> 'name', ''), '[\x00-\x1f/\\]+', '-', 'g')), 200), ''), 'attachment');
    v_type := nullif(left(btrim(coalesce(f ->> 'type', '')), 100), '');
    v_size := greatest(coalesce(nullif(f ->> 'size', '')::numeric, 0), 0)::bigint;
    v_reason := CASE
      WHEN chat.email_attachment_blocked(v_name, v_type) THEN 'Programs and scripts are not kept'
      WHEN v_size = 0 THEN 'The file was empty'
      WHEN v_size > 10485760 THEN 'Bigger than 10 MB'
      WHEN kept >= 10 THEN 'More than 10 attachments'
      WHEN total + v_size > 26214400 THEN 'The email''s attachments are over 25 MB'
    END;
    v_path := NULL;
    IF v_reason IS NULL THEN
      v_path := b.tenant_id::text || '/' || m.id::text || '/' || gen_random_uuid()::text || '-'
        || left(coalesce(nullif(regexp_replace(v_name, '[^A-Za-z0-9._-]+', '-', 'g'), ''), 'file'), 100);
      kept := kept + 1; total := total + v_size;
    END IF;
    INSERT INTO chat.email_attachments (tenant_id, thread_id, message_id, file_name, mime_type, size_bytes, storage_path, skipped)
    VALUES (b.tenant_id, m.thread_id, m.id, v_name, v_type, v_size, v_path, v_reason);
    out := out || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('index', i, 'path', v_path, 'skipped', v_reason)));
    i := i + 1;
  END LOOP;
  RETURN jsonb_build_object('ok', true, 'files', out);
END $$;

-- Storage rule for the webhook: only the exact path of an open slot, made in the last 15 minutes, with no file yet
CREATE OR REPLACE FUNCTION chat.email_attachment_can_upload(p_name TEXT)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM chat.email_attachments a
    WHERE a.storage_path = p_name AND a.created_at > now() - interval '15 minutes')
    AND NOT EXISTS (SELECT 1 FROM storage.objects o WHERE o.bucket_id = 'email-attachments' AND o.name = p_name);
$$;

-- Storage rule for people: members of the company in the first folder, for files the inbox recorded
CREATE OR REPLACE FUNCTION chat.email_attachment_can_read(p_name TEXT)
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT EXISTS (SELECT 1 FROM chat.email_attachments a JOIN public.tenant_members tm ON tm.tenant_id = a.tenant_id
    WHERE a.storage_path = p_name AND tm.user_id = auth.uid());
$$;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'storage' AND tablename = 'objects' AND policyname = 'email_attachments_upload') THEN
    CREATE POLICY email_attachments_upload ON storage.objects FOR INSERT TO anon, authenticated
      WITH CHECK (bucket_id = 'email-attachments' AND chat.email_attachment_can_upload(name));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'storage' AND tablename = 'objects' AND policyname = 'email_attachments_read') THEN
    CREATE POLICY email_attachments_read ON storage.objects FOR SELECT TO authenticated
      USING (bucket_id = 'email-attachments' AND chat.email_attachment_can_read(name));
  END IF;
END $$;

-- The thread screen, now with each message's attachments ('stored' is false until the file arrives)
CREATE OR REPLACE FUNCTION chat.email_thread(p_tenant UUID, p_thread UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE t chat.email_threads;
BEGIN
  PERFORM chat.email_require(p_tenant, 'read');
  SELECT * INTO t FROM chat.email_threads WHERE id = p_thread AND tenant_id = p_tenant;
  IF t.id IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  UPDATE chat.email_threads SET unread = false WHERE id = t.id AND unread;
  RETURN to_jsonb(t) || jsonb_build_object('messages', coalesce((SELECT jsonb_agg(jsonb_build_object('id', m.id, 'kind', m.kind,
      'from_address', m.from_address, 'from_name', m.from_name, 'to_address', m.to_address, 'subject', m.subject, 'body', m.body,
      'status', m.status, 'error', m.error, 'created_at', m.created_at, 'sent_at', m.sent_at,
      'author', m.author, 'author_name', (SELECT coalesce(u.raw_user_meta_data ->> 'full_name', u.email) FROM auth.users u WHERE u.id = m.author),
      'attachments', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.file_name, 'type', a.mime_type, 'size', a.size_bytes,
          'path', a.storage_path, 'skipped', a.skipped,
          'stored', a.storage_path IS NOT NULL AND EXISTS (SELECT 1 FROM storage.objects o WHERE o.bucket_id = 'email-attachments' AND o.name = a.storage_path)
        ) ORDER BY a.created_at, a.file_name) FROM chat.email_attachments a WHERE a.message_id = m.id AND a.tenant_id = p_tenant), '[]'::jsonb)
    ) ORDER BY m.created_at) FROM chat.email_messages m WHERE m.thread_id = t.id), '[]'::jsonb));
END $$;

REVOKE ALL ON FUNCTION chat.email_attachment_blocked(TEXT, TEXT), chat.email_attachments_add(TEXT, UUID, JSONB),
  chat.email_attachment_can_upload(TEXT), chat.email_attachment_can_read(TEXT) FROM PUBLIC, anon, authenticated;
-- The webhook holds no user session; the inbox token in p_token is the authentication
GRANT EXECUTE ON FUNCTION chat.email_attachments_add(TEXT, UUID, JSONB) TO anon, service_role;
-- Used inside the storage rules above
GRANT EXECUTE ON FUNCTION chat.email_attachment_can_upload(TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION chat.email_attachment_can_read(TEXT) TO authenticated;
