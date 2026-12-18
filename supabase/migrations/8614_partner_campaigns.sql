-- 8614 Partner campaigns (like Salesforce Distributed Marketing).
-- A brand company publishes an approved email campaign as a "kit". Its partner companies copy the kit into
-- their OWN marketing as a draft and send it through their own normal send path, so their own contact limits,
-- unsubscribes and sender apply. The brand never sends to a partner's customers and never sees their contacts:
-- it only sees counts (sent, opened, clicked) per partner.
--
-- Partner relationship: reuses the existing company group (accounting.company_groups / group_companies).
-- A company joins a group only when both sides accept an invite (accounting.group_companies_guard), so a
-- "partner" here is another company in the same group as the brand. No second relationship is created.
--
-- What a partner may change in a kit draft: only the extra text blocks for the fields the brand allowed
-- (greeting, partner name, phone, address, offer line), plus the draft's name, sender name, audience and
-- timing. The brand's blocks, subject and preview line are locked by a trigger on marketing.campaigns.

-- ───────────────────────── Tables ─────────────────────────

CREATE TABLE IF NOT EXISTS marketing.partner_kits (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id          UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,  -- the brand
  source_campaign_id UUID REFERENCES marketing.campaigns(id) ON DELETE SET NULL,
  name               TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 150),
  note               TEXT CHECK (length(note) <= 500),
  subject            TEXT CHECK (length(subject) <= 200),
  preheader          TEXT CHECK (length(preheader) <= 200),
  blocks             JSONB NOT NULL CHECK (jsonb_typeof(blocks) = 'array'),             -- locked body snapshot
  editable_fields    TEXT[] NOT NULL DEFAULT '{}'
                       CHECK (editable_fields <@ ARRAY['greeting', 'partner_name', 'phone', 'address', 'offer']::text[]),
  partner_tenants    UUID[] NOT NULL DEFAULT '{}' CHECK (cardinality(partner_tenants) <= 500),
  starts_on          DATE NOT NULL DEFAULT current_date,
  ends_on            DATE,
  status             TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'withdrawn')),
  created_by         UUID DEFAULT auth.uid(),
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (ends_on IS NULL OR ends_on >= starts_on)
);
CREATE INDEX IF NOT EXISTS idx_partner_kits_tenant ON marketing.partner_kits (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_partner_kits_partners ON marketing.partner_kits USING gin (partner_tenants);
ALTER TABLE marketing.partner_kits ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS marketing.partner_kit_uses (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,  -- the partner
  kit_id       UUID NOT NULL REFERENCES marketing.partner_kits(id) ON DELETE CASCADE,
  campaign_id  UUID REFERENCES marketing.campaigns(id) ON DELETE SET NULL,    -- the partner's own draft
  lock_start   INT NOT NULL CHECK (lock_start >= 0),                           -- where the locked blocks start
  lock_count   INT NOT NULL CHECK (lock_count >= 0),
  total_blocks INT NOT NULL CHECK (total_blocks >= lock_count),
  status       TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'removed')),
  created_by   UUID DEFAULT auth.uid(),
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_partner_kit_uses_tenant ON marketing.partner_kit_uses (tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_partner_kit_uses_kit ON marketing.partner_kit_uses (kit_id);
CREATE UNIQUE INDEX IF NOT EXISTS idx_partner_kit_uses_campaign ON marketing.partner_kit_uses (campaign_id) WHERE campaign_id IS NOT NULL;
ALTER TABLE marketing.partner_kit_uses ENABLE ROW LEVEL SECURITY;

-- Brand members read their own kits; partner members read their own uses. Nobody reads across companies here:
-- partners see kits only through kit_partner_list, which checks the group link.
DROP POLICY IF EXISTS partner_kits_member_read ON marketing.partner_kits;
CREATE POLICY partner_kits_member_read ON marketing.partner_kits FOR SELECT TO authenticated
  USING (marketing.is_member(tenant_id));
DROP POLICY IF EXISTS partner_kit_uses_member_read ON marketing.partner_kit_uses;
CREATE POLICY partner_kit_uses_member_read ON marketing.partner_kit_uses FOR SELECT TO authenticated
  USING (marketing.is_member(tenant_id));
REVOKE ALL ON marketing.partner_kits, marketing.partner_kit_uses FROM anon;
GRANT SELECT ON marketing.partner_kits, marketing.partner_kit_uses TO authenticated;

-- ───────────────────────── Partner link ─────────────────────────

-- True when both companies are in the same company group (both sides accepted the group invite).
CREATE OR REPLACE FUNCTION marketing.kit_linked(p_brand UUID, p_partner UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT p_brand IS NOT NULL AND p_partner IS NOT NULL AND p_brand <> p_partner AND EXISTS (
    SELECT 1 FROM accounting.group_companies a
    JOIN accounting.group_companies b ON b.group_id = a.group_id
    WHERE a.tenant_id = p_brand AND b.tenant_id = p_partner);
$$;
REVOKE ALL ON FUNCTION marketing.kit_linked(UUID, UUID) FROM PUBLIC, anon, authenticated;

-- A kit the partner may use right now: active, in its window, shared with it, and still linked.
CREATE OR REPLACE FUNCTION marketing.kit_open_to(p_kit marketing.partner_kits, p_partner UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT p_kit.status = 'active' AND p_kit.starts_on <= current_date
    AND (p_kit.ends_on IS NULL OR p_kit.ends_on >= current_date)
    AND p_partner = ANY (p_kit.partner_tenants)
    AND marketing.kit_linked(p_kit.tenant_id, p_partner);
$$;
REVOKE ALL ON FUNCTION marketing.kit_open_to(marketing.partner_kits, UUID) FROM PUBLIC, anon, authenticated;

-- ───────────────────────── Brand side ─────────────────────────

-- Publish one of the brand's email campaigns as a kit to chosen partner companies.
-- p_data: { name, note, editable_fields: [...], partners: [tenant ids], starts_on, ends_on }
CREATE OR REPLACE FUNCTION marketing.kit_publish(p_tenant UUID, p_campaign UUID, p_data JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  c marketing.campaigns;
  v_name TEXT := btrim(coalesce(p_data->>'name', ''));
  v_note TEXT := nullif(btrim(coalesce(p_data->>'note', '')), '');
  v_fields TEXT[];
  v_partners UUID[];
  v_start DATE := coalesce(nullif(p_data->>'starts_on', '')::date, current_date);
  v_end DATE := nullif(p_data->>'ends_on', '')::date;
  v_p UUID;
  v_id UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO c FROM marketing.campaigns WHERE id = p_campaign AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Campaign not found'; END IF;
  IF c.channel <> 'email' THEN RAISE EXCEPTION 'Only email campaigns can be shared as a kit'; END IF;
  IF jsonb_array_length(c.blocks) = 0 THEN RAISE EXCEPTION 'Add some content to the campaign before sharing it'; END IF;
  IF v_name = '' THEN v_name := c.name; END IF;
  IF length(v_name) > 150 THEN RAISE EXCEPTION 'Keep the kit name under 150 characters'; END IF;
  IF length(v_note) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters'; END IF;
  IF v_end IS NOT NULL AND v_end < v_start THEN RAISE EXCEPTION 'The end date must be on or after the start date'; END IF;

  SELECT coalesce(array_agg(DISTINCT f), '{}') INTO v_fields
  FROM jsonb_array_elements_text(coalesce(p_data->'editable_fields', '[]'::jsonb)) f;
  IF NOT v_fields <@ ARRAY['greeting', 'partner_name', 'phone', 'address', 'offer']::text[] THEN
    RAISE EXCEPTION 'Partners can only change the greeting, their name, phone, address and an offer line';
  END IF;

  SELECT coalesce(array_agg(DISTINCT x::uuid), '{}') INTO v_partners
  FROM jsonb_array_elements_text(coalesce(p_data->'partners', '[]'::jsonb)) x;
  IF cardinality(v_partners) = 0 THEN RAISE EXCEPTION 'Choose at least one partner company'; END IF;
  IF cardinality(v_partners) > 500 THEN RAISE EXCEPTION 'Too many partners for one kit'; END IF;
  FOREACH v_p IN ARRAY v_partners LOOP
    IF NOT marketing.kit_linked(p_tenant, v_p) THEN
      RAISE EXCEPTION 'You can only share kits with companies in your company group';
    END IF;
  END LOOP;
  IF jsonb_array_length(c.blocks) + cardinality(v_fields) > 40 THEN
    RAISE EXCEPTION 'The campaign has too many blocks to leave room for partner fields (40 at most)';
  END IF;

  IF (SELECT count(*) FROM marketing.partner_kits WHERE tenant_id = p_tenant AND status = 'active') >= 200 THEN
    RAISE EXCEPTION 'You have 200 active kits. Withdraw old ones to make room.';
  END IF;

  INSERT INTO marketing.partner_kits (tenant_id, source_campaign_id, name, note, subject, preheader, blocks,
    editable_fields, partner_tenants, starts_on, ends_on)
  VALUES (p_tenant, c.id, v_name, v_note, c.subject, c.preheader, c.blocks, v_fields, v_partners, v_start, v_end)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION marketing.kit_publish(UUID, UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.kit_publish(UUID, UUID, JSONB) TO authenticated;

-- Change who a kit is shared with (partners already holding a draft keep it).
CREATE OR REPLACE FUNCTION marketing.kit_set_partners(p_tenant UUID, p_id UUID, p_partners JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_partners UUID[];
  v_p UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT coalesce(array_agg(DISTINCT x::uuid), '{}') INTO v_partners
  FROM jsonb_array_elements_text(coalesce(p_partners, '[]'::jsonb)) x;
  IF cardinality(v_partners) > 500 THEN RAISE EXCEPTION 'Too many partners for one kit'; END IF;
  FOREACH v_p IN ARRAY v_partners LOOP
    IF NOT marketing.kit_linked(p_tenant, v_p) THEN
      RAISE EXCEPTION 'You can only share kits with companies in your company group';
    END IF;
  END LOOP;
  UPDATE marketing.partner_kits SET partner_tenants = v_partners, updated_at = now()
  WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Kit not found'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION marketing.kit_set_partners(UUID, UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.kit_set_partners(UUID, UUID, JSONB) TO authenticated;

-- Withdraw a kit: partners can no longer start new drafts from it. Drafts they already made are theirs.
CREATE OR REPLACE FUNCTION marketing.kit_withdraw(p_tenant UUID, p_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  UPDATE marketing.partner_kits SET status = 'withdrawn', updated_at = now() WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Kit not found'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION marketing.kit_withdraw(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.kit_withdraw(UUID, UUID) TO authenticated;

-- Brand view: its kits, and per partner only counts. No partner contact, address or campaign content leaves here.
CREATE OR REPLACE FUNCTION marketing.kit_brand_overview(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'can_manage', marketing.caller_manages(p_tenant),
    'linked', (SELECT coalesce(json_agg(json_build_object('id', t.id, 'name', t.name) ORDER BY t.name), '[]'::json)
      FROM public.tenants t
      WHERE marketing.kit_linked(p_tenant, t.id)
        AND t.id IN (SELECT b.tenant_id FROM accounting.group_companies a
                     JOIN accounting.group_companies b ON b.group_id = a.group_id WHERE a.tenant_id = p_tenant)),
    'campaigns', (SELECT coalesce(json_agg(json_build_object('id', c.id, 'name', c.name) ORDER BY c.created_at DESC), '[]'::json)
      FROM (SELECT * FROM marketing.campaigns WHERE tenant_id = p_tenant AND channel = 'email'
              AND jsonb_array_length(blocks) > 0 ORDER BY created_at DESC LIMIT 200) c),
    'kits', (SELECT coalesce(json_agg(k ORDER BY k.created_at DESC), '[]'::json) FROM (
      SELECT pk.id, pk.name, pk.note, pk.subject, pk.editable_fields, pk.partner_tenants, pk.starts_on, pk.ends_on,
        pk.status, pk.created_at,
        (SELECT coalesce(json_agg(r ORDER BY r.name), '[]'::json) FROM (
          SELECT t.id AS tenant_id, t.name,
            count(u.id) AS drafts,
            count(u.id) FILTER (WHERE c.status IN ('sending', 'sent')) AS launched,
            coalesce(sum(s.sent), 0) AS sent,
            coalesce(sum(s.opened), 0) AS opened,
            coalesce(sum(s.clicked), 0) AS clicked
          FROM public.tenants t
          LEFT JOIN marketing.partner_kit_uses u ON u.kit_id = pk.id AND u.tenant_id = t.id
          LEFT JOIN marketing.campaigns c ON c.id = u.campaign_id AND c.tenant_id = u.tenant_id
          LEFT JOIN LATERAL (
            SELECT count(*) FILTER (WHERE x.sent_at IS NOT NULL) AS sent,
                   count(*) FILTER (WHERE x.opened_at IS NOT NULL) AS opened,
                   count(*) FILTER (WHERE x.clicked_at IS NOT NULL) AS clicked
            FROM marketing.sends x
            WHERE x.campaign_id = u.campaign_id AND x.tenant_id = u.tenant_id AND NOT x.test_mode) s ON true
          WHERE t.id = ANY (pk.partner_tenants) OR t.id IN (SELECT u2.tenant_id FROM marketing.partner_kit_uses u2 WHERE u2.kit_id = pk.id)
          GROUP BY t.id, t.name) r) AS partners
      FROM marketing.partner_kits pk WHERE pk.tenant_id = p_tenant) k)
  );
END;
$$;
REVOKE ALL ON FUNCTION marketing.kit_brand_overview(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.kit_brand_overview(UUID) TO authenticated;

-- ───────────────────────── Partner side ─────────────────────────

-- Kits the partner company may use now, plus the drafts it already made from kits.
CREATE OR REPLACE FUNCTION marketing.kit_partner_list(p_tenant UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'can_manage', marketing.caller_manages(p_tenant),
    'kits', (SELECT coalesce(json_agg(json_build_object(
        'id', pk.id, 'brand', t.name, 'name', pk.name, 'note', pk.note, 'subject', pk.subject, 'blocks', pk.blocks,
        'editable_fields', pk.editable_fields, 'ends_on', pk.ends_on,
        'used', (SELECT count(*) FROM marketing.partner_kit_uses u WHERE u.kit_id = pk.id AND u.tenant_id = p_tenant))
        ORDER BY pk.created_at DESC), '[]'::json)
      FROM marketing.partner_kits pk JOIN public.tenants t ON t.id = pk.tenant_id
      WHERE p_tenant = ANY (pk.partner_tenants) AND marketing.kit_open_to(pk, p_tenant)),
    'uses', (SELECT coalesce(json_agg(json_build_object(
        'id', u.id, 'kit', pk.name, 'brand', t.name, 'campaign_id', u.campaign_id,
        'campaign_status', c.status, 'created_at', u.created_at) ORDER BY u.created_at DESC), '[]'::json)
      FROM marketing.partner_kit_uses u
      JOIN marketing.partner_kits pk ON pk.id = u.kit_id
      JOIN public.tenants t ON t.id = pk.tenant_id
      LEFT JOIN marketing.campaigns c ON c.id = u.campaign_id
      WHERE u.tenant_id = p_tenant)
  );
END;
$$;
REVOKE ALL ON FUNCTION marketing.kit_partner_list(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.kit_partner_list(UUID) TO authenticated;

-- "Use this kit": copy it into the partner's own campaigns as a draft. Each allowed field becomes its own text
-- block (greeting before the brand's body; offer, name, phone, address after). p_values: { greeting, offer, ... }
CREATE OR REPLACE FUNCTION marketing.kit_use(p_tenant UUID, p_kit UUID, p_values JSONB)
RETURNS UUID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  pk marketing.partner_kits;
  v_vals JSONB := coalesce(p_values, '{}'::jsonb);
  v_before JSONB := '[]'::jsonb;
  v_after JSONB := '[]'::jsonb;
  v_blocks JSONB;
  v_name TEXT;
  v_from TEXT;
  v_f TEXT;
  v_txt TEXT;
  r RECORD;
  v_id UUID;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  SELECT * INTO pk FROM marketing.partner_kits WHERE id = p_kit;
  IF NOT FOUND OR NOT marketing.kit_open_to(pk, p_tenant) THEN RAISE EXCEPTION 'Kit not found'; END IF;
  IF jsonb_typeof(v_vals) <> 'object' THEN RAISE EXCEPTION 'The partner details are not in the right shape'; END IF;
  IF (SELECT count(*) FROM marketing.campaigns WHERE tenant_id = p_tenant) >= 2000 THEN
    RAISE EXCEPTION 'You have 2000 campaigns. Delete old drafts to make room.';
  END IF;
  SELECT name INTO v_name FROM public.tenants WHERE id = p_tenant;

  FOREACH v_f IN ARRAY ARRAY['greeting', 'offer', 'partner_name', 'phone', 'address'] LOOP
    CONTINUE WHEN NOT v_f = ANY (pk.editable_fields);
    v_txt := btrim(coalesce(v_vals->>v_f, ''));
    IF v_txt = '' THEN
      v_txt := CASE v_f WHEN 'greeting' THEN 'Hi {{first_name}},' WHEN 'partner_name' THEN coalesce(v_name, '')
                        WHEN 'offer' THEN '' ELSE '' END;
    END IF;
    IF length(v_txt) > 500 THEN RAISE EXCEPTION 'Keep each partner field under 500 characters'; END IF;
    IF v_f = 'greeting' THEN
      v_before := v_before || jsonb_build_array(jsonb_build_object('type', 'text', 'text', v_txt));
    ELSE
      v_after := v_after || jsonb_build_array(jsonb_build_object('type', 'text', 'text', v_txt));
    END IF;
  END LOOP;
  v_blocks := v_before || pk.blocks || v_after;
  PERFORM marketing.check_blocks(v_blocks);

  v_from := CASE WHEN 'partner_name' = ANY (pk.editable_fields)
                 THEN coalesce(nullif(btrim(v_vals->>'partner_name'), ''), v_name) ELSE v_name END;
  SELECT * INTO r FROM marketing.render_email(p_tenant, pk.subject, pk.preheader, v_blocks);
  INSERT INTO marketing.campaigns (tenant_id, channel, name, subject, preheader, from_name, blocks, html, text_body, links,
    audience, utm_campaign)
  VALUES (p_tenant, 'email', left(pk.name, 150), pk.subject, pk.preheader, left(v_from, 100), v_blocks, r.html, r.text_body,
    r.links, '{}'::jsonb, marketing.utm_key(pk.name))
  RETURNING id INTO v_id;

  INSERT INTO marketing.partner_kit_uses (tenant_id, kit_id, campaign_id, lock_start, lock_count, total_blocks)
  VALUES (p_tenant, pk.id, v_id, jsonb_array_length(v_before), jsonb_array_length(pk.blocks), jsonb_array_length(v_blocks));
  RETURN v_id;
END;
$$;
REVOKE ALL ON FUNCTION marketing.kit_use(UUID, UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.kit_use(UUID, UUID, JSONB) TO authenticated;

-- ───────────────────────── Lock ─────────────────────────

-- Refuses any change to the locked parts of a kit draft, whatever path makes it (editor, RPC or direct SQL):
-- the brand's blocks must stay identical and in place, no blocks may be added or removed, partner blocks stay
-- text, and the subject, preview line and channel cannot change.
CREATE OR REPLACE FUNCTION marketing.kit_lock_guard()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  u marketing.partner_kit_uses;
  pk marketing.partner_kits;
  v_slice JSONB;
  i INT;
BEGIN
  SELECT * INTO u FROM marketing.partner_kit_uses WHERE campaign_id = NEW.id;
  IF NOT FOUND THEN RETURN NEW; END IF;
  SELECT * INTO pk FROM marketing.partner_kits WHERE id = u.kit_id;
  IF NOT FOUND THEN RETURN NEW; END IF;

  IF NEW.channel IS DISTINCT FROM OLD.channel OR NEW.tenant_id IS DISTINCT FROM OLD.tenant_id
     OR NEW.subject IS DISTINCT FROM pk.subject OR NEW.preheader IS DISTINCT FROM pk.preheader THEN
    RAISE EXCEPTION 'This campaign comes from a partner kit: the subject and preview line are locked' USING ERRCODE = '42501';
  END IF;
  IF jsonb_array_length(NEW.blocks) <> u.total_blocks THEN
    RAISE EXCEPTION 'This campaign comes from a partner kit: blocks can''t be added or removed' USING ERRCODE = '42501';
  END IF;
  SELECT coalesce(jsonb_agg(e ORDER BY n), '[]'::jsonb) INTO v_slice
  FROM jsonb_array_elements(NEW.blocks) WITH ORDINALITY AS t(e, n)
  WHERE n > u.lock_start AND n <= u.lock_start + u.lock_count;
  IF v_slice IS DISTINCT FROM pk.blocks THEN
    RAISE EXCEPTION 'This campaign comes from a partner kit: only your own fields can be changed, not the main message' USING ERRCODE = '42501';
  END IF;
  FOR i IN 0 .. u.total_blocks - 1 LOOP
    CONTINUE WHEN i >= u.lock_start AND i < u.lock_start + u.lock_count;
    IF NEW.blocks->i->>'type' IS DISTINCT FROM 'text' THEN
      RAISE EXCEPTION 'This campaign comes from a partner kit: your fields must stay plain text' USING ERRCODE = '42501';
    END IF;
  END LOOP;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION marketing.kit_lock_guard() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS partner_kit_lock ON marketing.campaigns;
CREATE TRIGGER partner_kit_lock BEFORE UPDATE OF blocks, subject, preheader, channel, tenant_id ON marketing.campaigns
  FOR EACH ROW EXECUTE FUNCTION marketing.kit_lock_guard();

-- Tells the campaign editor which blocks of a kit draft are the brand's locked ones, so it can show them
-- read-only instead of letting the partner make an edit the lock trigger would refuse. NULL when not a kit draft.
CREATE OR REPLACE FUNCTION marketing.kit_lock_of(p_tenant UUID, p_campaign UUID)
RETURNS JSON
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  u marketing.partner_kit_uses;
BEGIN
  IF NOT marketing.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO u FROM marketing.partner_kit_uses
   WHERE tenant_id = p_tenant AND campaign_id = p_campaign AND status = 'draft';
  IF NOT FOUND THEN RETURN NULL; END IF;
  RETURN json_build_object('start', u.lock_start, 'count', u.lock_count, 'total', u.total_blocks,
    'brand', (SELECT t.name FROM marketing.partner_kits pk JOIN public.tenants t ON t.id = pk.tenant_id WHERE pk.id = u.kit_id));
END;
$$;
REVOKE ALL ON FUNCTION marketing.kit_lock_of(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marketing.kit_lock_of(UUID, UUID) TO authenticated;
