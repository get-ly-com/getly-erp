-- 4716: Duplicate Order Detection
-- Detect similar orders within 24h window using similarity scoring

CREATE TABLE core_automation.order_similarity_cache (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.tenants(id) ON DELETE CASCADE,
  order_id uuid NOT NULL,

  -- Order fingerprint for comparison
  customer_id uuid NOT NULL,
  amount numeric(18, 2) NOT NULL,
  items_hash text NOT NULL, -- SHA256 of sorted item list
  shipping_address_hash text NOT NULL, -- SHA256 of address

  -- Similarity metrics
  similar_orders_24h integer DEFAULT 0,
  highest_similarity_score numeric(5, 2) DEFAULT 0, -- 0-100

  created_at timestamptz NOT NULL DEFAULT now(),

  CONSTRAINT valid_similarity CHECK (highest_similarity_score >= 0 AND highest_similarity_score <= 100)
);

CREATE INDEX idx_order_similarity_tenant_time ON core_automation.order_similarity_cache(tenant_id, created_at DESC);
CREATE INDEX idx_order_similarity_customer ON core_automation.order_similarity_cache(tenant_id, customer_id, created_at DESC);
CREATE INDEX idx_order_similarity_hash ON core_automation.order_similarity_cache(items_hash, shipping_address_hash);

ALTER TABLE core_automation.order_similarity_cache ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Order similarity: member read" ON core_automation.order_similarity_cache
  FOR SELECT USING (accounting.user_is_member(tenant_id));

CREATE POLICY "Order similarity: service key write" ON core_automation.order_similarity_cache
  FOR INSERT WITH CHECK (
    applied_by_service_key = current_setting('app.service_key', true)
    OR accounting.user_is_member(tenant_id)
  );

GRANT SELECT ON core_automation.order_similarity_cache TO authenticated;

-- Function to detect duplicate orders
CREATE OR REPLACE FUNCTION core_automation.detect_duplicate_orders(
  p_tenant_id uuid,
  p_customer_id uuid,
  p_amount numeric,
  p_items_hash text,
  p_shipping_address_hash text
) RETURNS TABLE (
  is_duplicate boolean,
  similar_order_count integer,
  highest_similarity numeric,
  similar_orders uuid[]
) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_now timestamptz := now();
  v_24h_ago timestamptz := v_now - '24 hours'::interval;
  v_exact_match_count integer;
  v_similar_items_count integer;
  v_similar_address_count integer;
  v_all_similar_count integer;
  v_max_similarity numeric;
  v_similar_order_ids uuid[];
BEGIN
  -- Exact match (same items AND same address)
  SELECT
    COUNT(*),
    MAX(GREATEST(
      CASE WHEN items_hash = p_items_hash AND shipping_address_hash = p_shipping_address_hash THEN 100 ELSE 0 END,
      CASE WHEN items_hash = p_items_hash THEN 85 ELSE 0 END,
      CASE WHEN ABS(amount - p_amount) < (p_amount * 0.1) THEN 70 ELSE 0 END
    )),
    ARRAY_AGG(order_id)
  INTO v_exact_match_count, v_max_similarity, v_similar_order_ids
  FROM core_automation.order_similarity_cache
  WHERE tenant_id = p_tenant_id
    AND customer_id = p_customer_id
    AND created_at > v_24h_ago
    AND (
      (items_hash = p_items_hash AND shipping_address_hash = p_shipping_address_hash)
      OR items_hash = p_items_hash
      OR ABS(amount - p_amount) < (p_amount * 0.1)
    );

  v_all_similar_count := COALESCE(v_exact_match_count, 0);
  v_max_similarity := COALESCE(v_max_similarity, 0);

  RETURN QUERY SELECT
    (v_max_similarity >= 85)::boolean,
    v_all_similar_count,
    v_max_similarity,
    COALESCE(v_similar_order_ids, '{}'::uuid[]);
END;
$$;

-- Function to hash order items (called from application layer)
CREATE OR REPLACE FUNCTION core_automation.hash_order_items(
  p_items jsonb
) RETURNS text LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
  -- Hash the sorted item list for consistent comparison
  RETURN encode(digest(p_items::text, 'sha256'), 'hex');
END;
$$;

COMMENT ON TABLE core_automation.order_similarity_cache IS 'Cache of recent orders with hashes for fast duplicate detection within 24h windows.';
COMMENT ON FUNCTION core_automation.detect_duplicate_orders IS 'Find similar orders within 24h. Returns similarity score (0-100) and matching order IDs.';
