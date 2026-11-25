-- 917: Comments and @mentions on invoices, bills, purchase orders and inventory items, through one shared
-- <RecordComments recordType recordId /> component (shown under the Files panel of migration 883's <Attachments />).
--
-- One row per comment in core.record_comments. The table is read and written only through the functions below; RLS is
-- on and the table is not granted to anyone (the same as core.attachments).
--
-- Who can do what (reusing migration 883's record checks, so comments follow the record exactly):
--   read    = core.attachment_can_read: a member of the company who can read the record itself (the module's view
--             permission through Access, the same as each table's access_view policy).
--   comment = core.attachment_can_add: read, plus not a viewer and Access does not deny '<module>.edit'.
--   edit    = the author, while they can still comment.
--   delete  = comment, plus the author, an owner or admin, or someone Access lets '<module>.delete'.
-- Mentions: the app sends the ids of the people picked from the @ list. Only members of the company who can read the
-- record themselves are kept (core.comment_user_can_read checks their membership and their Access rules), you can't
-- mention yourself, and up to 20 people per comment. Each kept person gets one bell notification through
-- crm.notifications (dedupe key 'comment:<id>:<user>', so edits never ring twice). The category comes from the link
-- (finance for /saas/accounting, operations for /saas/inventory), so the notification settings of 887 apply.
-- Limits: 4000 characters a comment, 500 comments a record.
-- Deleting a record removes its comments (AFTER DELETE triggers on the four record tables).

CREATE TABLE IF NOT EXISTS core.record_comments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  record_type text NOT NULL CHECK (record_type IN ('invoice', 'bill', 'purchase_order', 'item')),
  record_id uuid NOT NULL,
  body text NOT NULL CHECK (length(btrim(body)) BETWEEN 1 AND 4000),
  mentions uuid[] NOT NULL DEFAULT '{}' CHECK (cardinality(mentions) <= 20),
  author_id uuid DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  edited_at timestamptz
);
CREATE INDEX IF NOT EXISTS idx_core_record_comments_record ON core.record_comments (tenant_id, record_type, record_id, created_at);
CREATE INDEX IF NOT EXISTS idx_core_record_comments_author ON core.record_comments (author_id);
ALTER TABLE core.record_comments ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON core.record_comments FROM public, anon, authenticated;

-- Helpers ---------------------------------------------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION core.comment_type_ok(p_type text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT coalesce(p_type IN ('invoice', 'bill', 'purchase_order', 'item'), false); $$;

CREATE OR REPLACE FUNCTION core.comment_can_read(p_tenant uuid, p_type text, p_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT core.comment_type_ok(p_type) AND core.attachment_can_read(p_tenant, p_type, p_id); $$;

CREATE OR REPLACE FUNCTION core.comment_can_add(p_tenant uuid, p_type text, p_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT core.comment_type_ok(p_type) AND core.attachment_can_add(p_tenant, p_type, p_id); $$;

CREATE OR REPLACE FUNCTION core.comment_can_edit(c core.record_comments)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$ SELECT c.author_id = auth.uid() AND core.comment_can_add(c.tenant_id, c.record_type, c.record_id); $$;

CREATE OR REPLACE FUNCTION core.comment_can_delete(c core.record_comments)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT core.comment_can_add(c.tenant_id, c.record_type, c.record_id)
    AND (c.author_id = auth.uid()
      OR EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = c.tenant_id AND m.user_id = auth.uid() AND m.role IN ('owner', 'admin'))
      OR access.gate(c.tenant_id, core.attachment_module(c.record_type) || '.delete') = 'allow');
$$;

-- Could this other person read the record? Membership, the record's company, and their own Access rules for the
-- module's view permission (the same decision access.gate makes for the signed-in user, made for p_user).
-- Session rules (IP list, work hours, MFA) are checked when they open the record, not here.
CREATE OR REPLACE FUNCTION core.comment_user_can_read(p_tenant uuid, p_user uuid, p_type text, p_id uuid)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_module text := core.attachment_module(p_type);
  d jsonb;
BEGIN
  IF p_tenant IS NULL OR p_user IS NULL OR p_id IS NULL OR v_module IS NULL OR NOT core.comment_type_ok(p_type) THEN RETURN false; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p_tenant AND m.user_id = p_user) THEN RETURN false; END IF;
  IF core.attachment_record_tenant(p_type, p_id) IS DISTINCT FROM p_tenant THEN RETURN false; END IF;
  IF NOT access.has_layer(p_tenant, p_user) THEN RETURN true; END IF;
  d := access.decide(p_tenant, p_user, v_module || '.view');
  RETURN (d ->> 'allowed')::boolean OR d ->> 'why' = 'No rule gives this permission';
END;
$$;

-- What the bell calls the record, and where it opens
CREATE OR REPLACE FUNCTION core.comment_record_label(p_type text, p_id uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT CASE p_type
    WHEN 'invoice' THEN 'invoice ' || coalesce((SELECT nullif(invoice_number, '') FROM accounting.invoices WHERE id = p_id), '')
    WHEN 'bill' THEN 'bill ' || coalesce((SELECT nullif(bill_number, '') FROM accounting.bills WHERE id = p_id), '')
    WHEN 'purchase_order' THEN 'purchase order ' || coalesce((SELECT nullif(po_number, '') FROM accounting.purchase_orders WHERE id = p_id), '')
    WHEN 'item' THEN 'item ' || coalesce((SELECT nullif(name, '') FROM inventory.items WHERE id = p_id), '')
  END;
$$;

CREATE OR REPLACE FUNCTION core.comment_record_link(p_type text, p_id uuid)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE p_type
    WHEN 'invoice' THEN '/saas/accounting/invoice/' || p_id || '#comments'
    WHEN 'bill' THEN '/saas/accounting/bills?open=' || p_id
    WHEN 'purchase_order' THEN '/saas/accounting/purchase-orders?open=' || p_id
    WHEN 'item' THEN '/saas/inventory?open=' || p_id
  END;
$$;

-- Keeps the mentioned people who may read the record, without the author, without repeats, at most 20
CREATE OR REPLACE FUNCTION core.comment_clean_mentions(p_tenant uuid, p_type text, p_id uuid, p_mentions uuid[])
RETURNS uuid[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(array_agg(u ORDER BY first_at), '{}'::uuid[]) FROM (
    SELECT u, min(ord) AS first_at FROM unnest(coalesce(p_mentions, '{}'::uuid[])) WITH ORDINALITY AS x(u, ord)
    WHERE u IS NOT NULL AND u IS DISTINCT FROM auth.uid() AND core.comment_user_can_read(p_tenant, u, p_type, p_id)
    GROUP BY u ORDER BY min(ord) LIMIT 20) k;
$$;

-- Rings the bell for each person newly mentioned
CREATE OR REPLACE FUNCTION core.comment_notify(c core.record_comments, p_users uuid[])
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_who text := coalesce(core.attachment_person(c.author_id), 'Someone');
  v_what text := btrim(core.comment_record_label(c.record_type, c.record_id));
  v_count int;
BEGIN
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT c.tenant_id, u, left(v_who || ' mentioned you on ' || v_what, 200),
    left(regexp_replace(btrim(c.body), '\s+', ' ', 'g'), 300), core.comment_record_link(c.record_type, c.record_id),
    'comment:' || c.id || ':' || u
  FROM unnest(coalesce(p_users, '{}'::uuid[])) AS u
  WHERE EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = c.tenant_id AND m.user_id = u)
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

CREATE OR REPLACE FUNCTION core.comment_json(c core.record_comments)
RETURNS json LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT json_build_object('id', c.id, 'body', c.body, 'author_id', c.author_id, 'author', core.attachment_person(c.author_id),
    'mine', c.author_id = auth.uid(), 'created_at', c.created_at, 'edited_at', c.edited_at,
    'mentions', (SELECT coalesce(json_agg(json_build_object('id', u, 'name', core.attachment_person(u)) ORDER BY ord), '[]'::json)
                 FROM unnest(c.mentions) WITH ORDINALITY AS x(u, ord)),
    'can_edit', core.comment_can_edit(c), 'can_delete', core.comment_can_delete(c));
$$;

-- RPCs ------------------------------------------------------------------------------------------------------------------

-- Comments on a record, oldest first, and the people who can be mentioned (members who can read the record)
CREATE OR REPLACE FUNCTION core.comments_list(p_tenant uuid, p_type text, p_record uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_can_add boolean;
BEGIN
  IF NOT core.comment_can_read(p_tenant, p_type, p_record) THEN
    RAISE EXCEPTION 'You can''t see this record' USING ERRCODE = '42501';
  END IF;
  v_can_add := core.comment_can_add(p_tenant, p_type, p_record);
  RETURN json_build_object(
    'comments', (SELECT coalesce(json_agg(core.comment_json(c) ORDER BY c.created_at, c.id), '[]'::json)
      FROM core.record_comments c WHERE c.tenant_id = p_tenant AND c.record_type = p_type AND c.record_id = p_record),
    'can_add', v_can_add,
    'people', CASE WHEN v_can_add THEN (
      SELECT coalesce(json_agg(json_build_object('id', p.user_id, 'name', p.name) ORDER BY lower(p.name)), '[]'::json)
      FROM (SELECT m.user_id, coalesce(core.attachment_person(m.user_id), 'Team member') AS name
            FROM public.tenant_members m
            WHERE m.tenant_id = p_tenant AND m.user_id IS DISTINCT FROM auth.uid()
              AND core.comment_user_can_read(p_tenant, m.user_id, p_type, p_record)) p)
      ELSE '[]'::json END,
    'max_length', 4000);
END;
$$;

CREATE OR REPLACE FUNCTION core.comment_add(p_tenant uuid, p_type text, p_record uuid, p_body text, p_mentions uuid[] DEFAULT '{}')
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_body text := btrim(coalesce(p_body, ''));
  c core.record_comments;
  v_sent int;
BEGIN
  IF NOT core.comment_can_add(p_tenant, p_type, p_record) THEN
    RAISE EXCEPTION 'You can''t comment on this record' USING ERRCODE = '42501';
  END IF;
  IF v_body = '' THEN RAISE EXCEPTION 'Write a comment first'; END IF;
  IF length(v_body) > 4000 THEN RAISE EXCEPTION 'Comments can be up to 4000 characters'; END IF;
  IF (SELECT count(*) FROM core.record_comments WHERE tenant_id = p_tenant AND record_type = p_type AND record_id = p_record) >= 500 THEN
    RAISE EXCEPTION 'This record has 500 comments, the most it can hold. Delete an old one to add another.';
  END IF;
  INSERT INTO core.record_comments (tenant_id, record_type, record_id, body, mentions, author_id)
  VALUES (p_tenant, p_type, p_record, v_body, core.comment_clean_mentions(p_tenant, p_type, p_record, p_mentions), auth.uid())
  RETURNING * INTO c;
  v_sent := core.comment_notify(c, c.mentions);
  RETURN json_build_object('comment', core.comment_json(c), 'notified', v_sent);
END;
$$;

-- The author changes the text. People newly mentioned get a bell; people already mentioned don't get another.
CREATE OR REPLACE FUNCTION core.comment_edit(p_tenant uuid, p_id uuid, p_body text, p_mentions uuid[] DEFAULT '{}')
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_body text := btrim(coalesce(p_body, ''));
  c core.record_comments;
  v_old uuid[];
  v_sent int;
BEGIN
  SELECT * INTO c FROM core.record_comments WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR NOT core.comment_can_read(c.tenant_id, c.record_type, c.record_id) THEN
    RAISE EXCEPTION 'Comment not found';
  END IF;
  IF NOT core.comment_can_edit(c) THEN
    RAISE EXCEPTION 'Only the person who wrote this comment can change it' USING ERRCODE = '42501';
  END IF;
  IF v_body = '' THEN RAISE EXCEPTION 'Write a comment first'; END IF;
  IF length(v_body) > 4000 THEN RAISE EXCEPTION 'Comments can be up to 4000 characters'; END IF;
  v_old := c.mentions;
  UPDATE core.record_comments
     SET body = v_body, mentions = core.comment_clean_mentions(c.tenant_id, c.record_type, c.record_id, p_mentions), edited_at = now()
   WHERE id = c.id
  RETURNING * INTO c;
  v_sent := core.comment_notify(c, ARRAY(SELECT u FROM unnest(c.mentions) u WHERE NOT (u = ANY (v_old))));
  RETURN json_build_object('comment', core.comment_json(c), 'notified', v_sent);
END;
$$;

CREATE OR REPLACE FUNCTION core.comment_delete(p_tenant uuid, p_id uuid)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c core.record_comments;
BEGIN
  SELECT * INTO c FROM core.record_comments WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR NOT core.comment_can_read(c.tenant_id, c.record_type, c.record_id) THEN
    RAISE EXCEPTION 'Comment not found';
  END IF;
  IF NOT core.comment_can_delete(c) THEN
    RAISE EXCEPTION 'Only the person who wrote this comment, or an owner or admin, can delete it' USING ERRCODE = '42501';
  END IF;
  DELETE FROM core.record_comments WHERE id = c.id;
  RETURN json_build_object('deleted', true);
END;
$$;

-- A deleted record takes its comments with it -----------------------------------------------------------------------

CREATE OR REPLACE FUNCTION core.record_comments_cleanup()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  DELETE FROM core.record_comments WHERE tenant_id = OLD.tenant_id AND record_type = TG_ARGV[0] AND record_id = OLD.id;
  RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS trg_record_comments_cleanup ON accounting.invoices;
CREATE TRIGGER trg_record_comments_cleanup AFTER DELETE ON accounting.invoices
  FOR EACH ROW EXECUTE FUNCTION core.record_comments_cleanup('invoice');
DROP TRIGGER IF EXISTS trg_record_comments_cleanup ON accounting.bills;
CREATE TRIGGER trg_record_comments_cleanup AFTER DELETE ON accounting.bills
  FOR EACH ROW EXECUTE FUNCTION core.record_comments_cleanup('bill');
DROP TRIGGER IF EXISTS trg_record_comments_cleanup ON accounting.purchase_orders;
CREATE TRIGGER trg_record_comments_cleanup AFTER DELETE ON accounting.purchase_orders
  FOR EACH ROW EXECUTE FUNCTION core.record_comments_cleanup('purchase_order');
DROP TRIGGER IF EXISTS trg_record_comments_cleanup ON inventory.items;
CREATE TRIGGER trg_record_comments_cleanup AFTER DELETE ON inventory.items
  FOR EACH ROW EXECUTE FUNCTION core.record_comments_cleanup('item');

-- Grants ----------------------------------------------------------------------------------------------------------------

REVOKE ALL ON FUNCTION core.comment_type_ok(text), core.comment_can_read(uuid, text, uuid), core.comment_can_add(uuid, text, uuid),
  core.comment_can_edit(core.record_comments), core.comment_can_delete(core.record_comments),
  core.comment_user_can_read(uuid, uuid, text, uuid), core.comment_record_label(text, uuid), core.comment_record_link(text, uuid),
  core.comment_clean_mentions(uuid, text, uuid, uuid[]), core.comment_notify(core.record_comments, uuid[]),
  core.comment_json(core.record_comments), core.record_comments_cleanup()
  FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION core.comments_list(uuid, text, uuid), core.comment_add(uuid, text, uuid, text, uuid[]),
  core.comment_edit(uuid, uuid, text, uuid[]), core.comment_delete(uuid, uuid)
  FROM public, anon;
GRANT EXECUTE ON FUNCTION core.comments_list(uuid, text, uuid), core.comment_add(uuid, text, uuid, text, uuid[]),
  core.comment_edit(uuid, uuid, text, uuid[]), core.comment_delete(uuid, uuid)
  TO authenticated;

SELECT access.apply_view_policies();
SELECT access.apply_own_policies();
NOTIFY pgrst, 'reload schema';
