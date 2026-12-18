-- 7101 Customer display pairing (POS vs Square gap 2, first slice).
--
-- A tablet or second screen shows the open till's sale to the customer. The till shows a 6-digit code;
-- the tablet types it in once and is paired to that till's open shift.
--   commerce.pos_display_pairs   one row per pairing code. Expires after 10 minutes, single use.
--                                The channel_key is a random secret that names the live channel,
--                                so only the till and the paired tablet know it.
--   pos_display_start            till side (members). Makes a code for an open shift.
--   pos_display_pair             tablet side (anonymous allowed). Trades a valid code for the channel key.
-- Live cart messages travel over Supabase Realtime broadcast, not through these tables.
-- Additive only. No AI.

CREATE TABLE IF NOT EXISTS commerce.pos_display_pairs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  shift_id UUID NOT NULL REFERENCES commerce.shifts(id) ON DELETE CASCADE,
  code TEXT NOT NULL CHECK (code ~ '^[0-9]{6}$'),
  channel_key TEXT NOT NULL,
  created_by UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ NOT NULL,
  paired_at TIMESTAMPTZ
);
-- Two live codes can never be the same.
CREATE UNIQUE INDEX IF NOT EXISTS pos_display_pairs_live_code
  ON commerce.pos_display_pairs (code) WHERE paired_at IS NULL;
ALTER TABLE commerce.pos_display_pairs ENABLE ROW LEVEL SECURITY;
-- No policies: read and written only through the functions below.

CREATE OR REPLACE FUNCTION commerce.pos_display_start(p_tenant UUID, p_shift UUID)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  v_code TEXT;
  v_tries INT := 0;
  v_row commerce.pos_display_pairs;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF NOT EXISTS (
    SELECT 1 FROM commerce.shifts sh
    WHERE sh.id = p_shift AND sh.tenant_id = p_tenant AND sh.closed_at IS NULL
  ) THEN
    RAISE EXCEPTION 'Open the register before you connect a customer display';
  END IF;

  -- Replace any code this till has not used yet, so only one is live per till.
  DELETE FROM commerce.pos_display_pairs
  WHERE tenant_id = p_tenant AND shift_id = p_shift AND paired_at IS NULL;

  LOOP
    v_tries := v_tries + 1;
    v_code := lpad((floor(random() * 900000) + 100000)::INT::TEXT, 6, '0');
    BEGIN
      INSERT INTO commerce.pos_display_pairs (tenant_id, shift_id, code, channel_key, created_by, expires_at)
      VALUES (
        p_tenant, p_shift, v_code,
        md5(gen_random_uuid()::TEXT || random()::TEXT),
        auth.uid(), now() + interval '10 minutes'
      )
      RETURNING * INTO v_row;
      EXIT;
    EXCEPTION WHEN unique_violation THEN
      IF v_tries >= 20 THEN RAISE EXCEPTION 'No display code is free right now, try again'; END IF;
    END;
  END LOOP;

  RETURN jsonb_build_object('id', v_row.id, 'code', v_row.code, 'expires_at', v_row.expires_at, 'channel_key', v_row.channel_key);
END $$;

CREATE OR REPLACE FUNCTION commerce.pos_display_pair(p_code TEXT)
RETURNS JSONB LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_row commerce.pos_display_pairs;
BEGIN
  IF p_code IS NULL OR p_code !~ '^[0-9]{6}$' THEN
    RAISE EXCEPTION 'That code is not right';
  END IF;

  -- Single use: the first tablet to pair takes the code, and it can't be paired again.
  UPDATE commerce.pos_display_pairs p
  SET paired_at = now()
  WHERE p.code = p_code AND p.paired_at IS NULL AND p.expires_at > now()
    AND EXISTS (SELECT 1 FROM commerce.shifts sh WHERE sh.id = p.shift_id AND sh.closed_at IS NULL)
  RETURNING * INTO v_row;

  IF v_row.id IS NULL THEN
    RAISE EXCEPTION 'That code is not right or has expired. Make a new one on the till';
  END IF;

  RETURN jsonb_build_object('id', v_row.id, 'channel_key', v_row.channel_key);
END $$;

REVOKE ALL ON FUNCTION commerce.pos_display_start(UUID, UUID) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION commerce.pos_display_pair(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION commerce.pos_display_start(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.pos_display_pair(TEXT) TO anon, authenticated;
