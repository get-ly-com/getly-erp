-- Team chat guests: a person from outside the company is invited by email into ONE channel.
-- They must accept before they see anything. Guests never get company-wide access: they are not
-- added to public.tenant_members, so the company-wide functions (home, directory, search, mentions...)
-- keep refusing them. The guest functions below resolve the company from the channel, never from a
-- client-supplied tenant, and only ever read or post in the single channel they were invited to.

ALTER TABLE discuss.members ADD COLUMN IF NOT EXISTS is_guest BOOLEAN NOT NULL DEFAULT false;

CREATE TABLE IF NOT EXISTS discuss.guest_invites (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL,
  channel_id UUID NOT NULL REFERENCES discuss.channels(id) ON DELETE CASCADE,
  email TEXT NOT NULL CHECK (length(email) BETWEEN 3 AND 254 AND email = lower(email)),
  invited_by UUID NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  accepted_at TIMESTAMPTZ,
  accepted_by UUID,
  revoked_at TIMESTAMPTZ
);
CREATE UNIQUE INDEX IF NOT EXISTS guest_invites_pending ON discuss.guest_invites (channel_id, email)
  WHERE accepted_at IS NULL AND revoked_at IS NULL;
ALTER TABLE discuss.guest_invites ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON discuss.guest_invites FROM anon, authenticated;

-- Invite someone by email into one channel (channel admins, or the company's owners/admins).
CREATE OR REPLACE FUNCTION discuss.guest_invite(p_tenant uuid, p_channel uuid, p_email text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
  v_email TEXT := lower(btrim(coalesce(p_email, '')));
  c discuss.channels;
  v_id UUID;
BEGIN
  SELECT * INTO c FROM discuss.channels WHERE id = p_channel AND tenant_id = p_tenant;
  IF NOT FOUND OR c.kind <> 'channel' OR c.archived_at IS NOT NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF NOT discuss.can_manage(p_channel) THEN RAISE EXCEPTION 'Only the channel''s admins can invite guests'; END IF;
  IF v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(v_email) > 254 THEN RAISE EXCEPTION 'Enter a valid email address'; END IF;
  IF (SELECT count(*) FROM discuss.members WHERE channel_id = p_channel AND is_guest) >= 50 THEN
    RAISE EXCEPTION 'A channel can have up to 50 guests';
  END IF;
  INSERT INTO discuss.guest_invites (tenant_id, channel_id, email, invited_by)
    VALUES (p_tenant, p_channel, v_email, v_user)
    ON CONFLICT (channel_id, email) WHERE accepted_at IS NULL AND revoked_at IS NULL DO NOTHING
    RETURNING id INTO v_id;
  -- Same answer whether or not the email has an ErpJoy account: nothing reveals who exists.
  RETURN jsonb_build_object('invited', true, 'id', v_id);
END;
$function$;

-- Invites waiting for the signed-in person (matched on the email they signed in with).
CREATE OR REPLACE FUNCTION discuss.guest_invites_for_me()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_email TEXT := lower(coalesce(auth.jwt() ->> 'email', ''));
BEGIN
  IF auth.uid() IS NULL OR v_email = '' THEN RETURN '[]'::jsonb; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object('id', i.id, 'channel', c.name, 'topic', c.topic, 'invited_at', i.created_at) ORDER BY i.created_at)
    FROM discuss.guest_invites i JOIN discuss.channels c ON c.id = i.channel_id
    WHERE i.email = v_email AND i.accepted_at IS NULL AND i.revoked_at IS NULL AND c.archived_at IS NULL
  ), '[]'::jsonb);
END;
$function$;

-- Accept an invite: joins the channel as a guest from that moment on.
CREATE OR REPLACE FUNCTION discuss.guest_accept(p_invite uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
  v_email TEXT := lower(coalesce(auth.jwt() ->> 'email', ''));
  i discuss.guest_invites;
BEGIN
  SELECT * INTO i FROM discuss.guest_invites WHERE id = p_invite FOR UPDATE;
  IF NOT FOUND OR i.email <> v_email OR i.accepted_at IS NOT NULL OR i.revoked_at IS NOT NULL THEN
    RAISE EXCEPTION 'That invitation isn''t available';
  END IF;
  -- clock_timestamp(), not now(): now() is the transaction start, so the join time must be the actual moment.
  INSERT INTO discuss.members (channel_id, tenant_id, user_id, role, is_guest, joined_at)
    VALUES (i.channel_id, i.tenant_id, v_user, 'member', true, clock_timestamp())
    ON CONFLICT (channel_id, user_id) DO UPDATE SET is_guest = true, joined_at = clock_timestamp();
  UPDATE discuss.guest_invites SET accepted_at = clock_timestamp(), accepted_by = v_user WHERE id = i.id;
  RETURN jsonb_build_object('channel_id', i.channel_id);
END;
$function$;

-- Revoke a guest's access (and any pending invite) in one channel.
CREATE OR REPLACE FUNCTION discuss.guest_revoke(p_tenant uuid, p_channel uuid, p_guest uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT discuss.can_manage(p_channel) OR NOT EXISTS (SELECT 1 FROM discuss.channels WHERE id = p_channel AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Only the channel''s admins can remove guests';
  END IF;
  DELETE FROM discuss.members WHERE channel_id = p_channel AND user_id = p_guest AND is_guest;
  UPDATE discuss.guest_invites SET revoked_at = now()
    WHERE channel_id = p_channel AND accepted_by IS NOT DISTINCT FROM p_guest AND revoked_at IS NULL;
  RETURN jsonb_build_object('revoked', true);
END;
$function$;

-- The channels this person is a guest in (no company context needed).
CREATE OR REPLACE FUNCTION discuss.guest_channels()
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  SELECT coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'topic', c.topic, 'tenant_id', c.tenant_id,
      'joined_at', m.joined_at, 'last_message_at', c.last_message_at) ORDER BY c.name), '[]'::jsonb)
  FROM discuss.members m JOIN discuss.channels c ON c.id = m.channel_id
  WHERE m.user_id = auth.uid() AND m.is_guest AND c.archived_at IS NULL;
$function$;

-- Only this guest's own window: messages from the moment they joined, oldest first. Newest page first
-- when p_before is null, so the client can page backwards.
CREATE OR REPLACE FUNCTION discuss.guest_messages(p_channel uuid, p_before bigint, p_limit integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  m discuss.members;
  v_limit INT := least(greatest(coalesce(p_limit, 50), 1), 100);
BEGIN
  SELECT * INTO m FROM discuss.members WHERE channel_id = p_channel AND user_id = auth.uid() AND is_guest;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN coalesce((
    SELECT jsonb_agg(x ORDER BY (x->>'id')::bigint)
    FROM (
      SELECT jsonb_build_object('id', msg.id, 'user_id', msg.user_id, 'name', discuss.display_name(msg.tenant_id, msg.user_id),
        'kind', msg.kind, 'body', CASE WHEN msg.deleted_at IS NULL THEN msg.body ELSE '' END, 'deleted', msg.deleted_at IS NOT NULL,
        'created_at', msg.created_at, 'edited_at', msg.edited_at, 'mine', msg.user_id = auth.uid()) AS x
      FROM discuss.messages msg
      WHERE msg.channel_id = p_channel AND msg.parent_id IS NULL
        AND msg.created_at >= m.joined_at
        AND (p_before IS NULL OR msg.id < p_before)
      ORDER BY msg.id DESC
      LIMIT v_limit
    ) q
  ), '[]'::jsonb);
END;
$function$;

-- A guest posts in their one channel. The company comes from the channel, never from the client.
CREATE OR REPLACE FUNCTION discuss.guest_post(p_channel uuid, p_body text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user UUID := discuss.require_user();
  c discuss.channels;
  v_body TEXT := btrim(coalesce(p_body, ''));
  v_id BIGINT;
BEGIN
  SELECT * INTO c FROM discuss.channels WHERE id = p_channel AND archived_at IS NULL;
  IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM discuss.members WHERE channel_id = p_channel AND user_id = v_user AND is_guest) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF v_body = '' THEN RAISE EXCEPTION 'Write a message first'; END IF;
  IF length(v_body) > 4000 THEN RAISE EXCEPTION 'Keep messages under 4,000 characters'; END IF;
  INSERT INTO discuss.messages (tenant_id, channel_id, user_id, kind, body)
    VALUES (c.tenant_id, c.id, v_user, 'text', v_body) RETURNING id INTO v_id;
  UPDATE discuss.channels SET last_message_id = v_id, last_message_at = now() WHERE id = c.id;
  RETURN jsonb_build_object('id', v_id);
END;
$function$;

-- Channel admins see their guests and the invitations still waiting.
CREATE OR REPLACE FUNCTION discuss.list_guests(p_tenant uuid, p_channel uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT discuss.can_manage(p_channel) OR NOT EXISTS (SELECT 1 FROM discuss.channels WHERE id = p_channel AND tenant_id = p_tenant) THEN
    RAISE EXCEPTION 'Only the channel''s admins can see guests';
  END IF;
  RETURN jsonb_build_object(
    'guests', coalesce((SELECT jsonb_agg(jsonb_build_object('user_id', m.user_id, 'name', discuss.display_name(p_tenant, m.user_id), 'joined_at', m.joined_at) ORDER BY m.joined_at)
      FROM discuss.members m WHERE m.channel_id = p_channel AND m.is_guest), '[]'::jsonb),
    'pending', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'email', i.email, 'invited_at', i.created_at) ORDER BY i.created_at)
      FROM discuss.guest_invites i WHERE i.channel_id = p_channel AND i.accepted_at IS NULL AND i.revoked_at IS NULL), '[]'::jsonb));
END;
$function$;
