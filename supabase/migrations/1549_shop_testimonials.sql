-- Migration: 1507 - Shop Testimonials
-- Description: Add testimonials section type for shop storefronts
-- Date: 2026-11-25

-- Create testimonials table
CREATE TABLE IF NOT EXISTS commerce.testimonials (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES auth.tenants(id) ON DELETE CASCADE,
  text text NOT NULL,
  author varchar(255) NOT NULL,
  role varchar(255),
  photo_url varchar(2048),
  stars smallint CHECK (stars >= 1 AND stars <= 5),
  sort integer DEFAULT 0,
  created_at timestamp with time zone DEFAULT now(),
  updated_at timestamp with time zone DEFAULT now()
);

-- Indexes
CREATE INDEX idx_testimonials_tenant ON commerce.testimonials(tenant_id);
CREATE INDEX idx_testimonials_sort ON commerce.testimonials(tenant_id, sort);

-- RLS policies
ALTER TABLE commerce.testimonials ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Tenants can read testimonials for their shop"
  ON commerce.testimonials FOR SELECT
  USING (tenant_id = auth.jwt() -> 'tenant_id'::text);

CREATE POLICY "Shop owners can insert testimonials"
  ON commerce.testimonials FOR INSERT
  WITH CHECK (tenant_id = auth.jwt() -> 'tenant_id'::text);

CREATE POLICY "Shop owners can update their testimonials"
  ON commerce.testimonials FOR UPDATE
  USING (tenant_id = auth.jwt() -> 'tenant_id'::text);

CREATE POLICY "Shop owners can delete their testimonials"
  ON commerce.testimonials FOR DELETE
  USING (tenant_id = auth.jwt() -> 'tenant_id'::text);

-- Function to validate testimonial data
CREATE OR REPLACE FUNCTION commerce.validate_testimonial(
  p_text text,
  p_author varchar,
  p_role varchar,
  p_photo_url varchar,
  p_stars smallint
)
RETURNS boolean AS $$
BEGIN
  -- Validate required fields
  IF p_text IS NULL OR TRIM(p_text) = '' THEN
    RETURN false;
  END IF;

  IF p_author IS NULL OR TRIM(p_author) = '' THEN
    RETURN false;
  END IF;

  -- Validate photo URL if provided
  IF p_photo_url IS NOT NULL AND p_photo_url != '' THEN
    IF NOT (p_photo_url LIKE 'https://%') THEN
      RETURN false;
    END IF;

    -- Max URL length
    IF LENGTH(p_photo_url) > 2048 THEN
      RETURN false;
    END IF;
  END IF;

  -- Validate star rating if provided
  IF p_stars IS NOT NULL THEN
    IF p_stars < 1 OR p_stars > 5 THEN
      RETURN false;
    END IF;
  END IF;

  -- Validate text length (reasonable limit for testimonials)
  IF LENGTH(p_text) > 1000 THEN
    RETURN false;
  END IF;

  -- Validate author name length
  IF LENGTH(p_author) > 255 THEN
    RETURN false;
  END IF;

  RETURN true;
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- Function to get testimonials for a shop
CREATE OR REPLACE FUNCTION commerce.get_testimonials(p_tenant uuid)
RETURNS TABLE (
  id uuid,
  text text,
  author varchar,
  role varchar,
  photo_url varchar,
  stars smallint,
  sort integer,
  created_at timestamp with time zone
) AS $$
BEGIN
  RETURN QUERY
  SELECT
    t.id,
    t.text,
    t.author,
    t.role,
    t.photo_url,
    t.stars,
    t.sort,
    t.created_at
  FROM commerce.testimonials t
  WHERE t.tenant_id = p_tenant
  ORDER BY t.sort ASC, t.created_at DESC;
END;
$$ LANGUAGE plpgsql STABLE;

-- Function to save testimonials (batch operation)
CREATE OR REPLACE FUNCTION commerce.save_testimonials(
  p_tenant uuid,
  p_testimonials jsonb
)
RETURNS jsonb AS $$
DECLARE
  v_testimonial jsonb;
  v_result jsonb := '[]'::jsonb;
  v_sort integer := 0;
BEGIN
  -- Delete existing testimonials for this tenant
  DELETE FROM commerce.testimonials WHERE tenant_id = p_tenant;

  -- Insert new testimonials
  FOR v_testimonial IN SELECT jsonb_array_elements(p_testimonials)
  LOOP
    -- Validate each testimonial
    IF NOT commerce.validate_testimonial(
      v_testimonial ->> 'text',
      v_testimonial ->> 'author',
      v_testimonial ->> 'role',
      v_testimonial ->> 'photo_url',
      (v_testimonial ->> 'stars')::smallint
    ) THEN
      CONTINUE;
    END IF;

    -- Insert testimonial
    INSERT INTO commerce.testimonials (
      tenant_id,
      text,
      author,
      role,
      photo_url,
      stars,
      sort
    ) VALUES (
      p_tenant,
      v_testimonial ->> 'text',
      v_testimonial ->> 'author',
      v_testimonial ->> 'role',
      v_testimonial ->> 'photo_url',
      (v_testimonial ->> 'stars')::smallint,
      v_sort
    );

    v_sort := v_sort + 1;
  END LOOP;

  -- Return success with count
  RETURN jsonb_build_object(
    'success', true,
    'count', v_sort
  );
END;
$$ LANGUAGE plpgsql;

-- Update existing clean_sections function to accept testimonials type
-- (This assumes clean_sections exists from migration 1506)
-- If it doesn't exist, create a stub version:
CREATE OR REPLACE FUNCTION commerce.clean_sections(p_sections jsonb)
RETURNS jsonb AS $$
DECLARE
  v_section jsonb;
  v_result jsonb := '[]'::jsonb;
  v_has_products boolean := false;
BEGIN
  -- Max 15 sections
  IF jsonb_array_length(p_sections) > 15 THEN
    RAISE EXCEPTION 'Maximum 15 sections allowed';
  END IF;

  -- Process each section
  FOR v_section IN SELECT jsonb_array_elements(p_sections)
  LOOP
    -- Validate section type
    IF NOT (v_section ->> 'type' IN ('hero', 'trust', 'featured', 'collections', 'products', 'text', 'image_text', 'faq', 'testimonials')) THEN
      CONTINUE;
    END IF;

    -- Validate image URLs if present
    IF v_section ->> 'image_url' IS NOT NULL THEN
      IF NOT (v_section ->> 'image_url' LIKE 'https://%') THEN
        CONTINUE;
      END IF;
    END IF;

    -- Track if we have a products section
    IF v_section ->> 'type' = 'products' THEN
      v_has_products := true;
    END IF;

    v_result := v_result || jsonb_build_array(v_section);
  END LOOP;

  -- Ensure products section exists
  IF NOT v_has_products THEN
    v_result := v_result || jsonb_build_array(
      jsonb_build_object(
        'id', 'products',
        'type', 'products',
        'title', 'All products'
      )
    );
  END IF;

  -- Max 30KB payload
  IF pg_column_size(v_result) > 30720 THEN
    RAISE EXCEPTION 'Section data too large (max 30KB)';
  END IF;

  RETURN v_result;
END;
$$ LANGUAGE plpgsql;

-- Grant permissions
GRANT SELECT, INSERT, UPDATE, DELETE ON commerce.testimonials TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.validate_testimonial TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.get_testimonials TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.save_testimonials TO authenticated;
GRANT EXECUTE ON FUNCTION commerce.clean_sections TO authenticated;
