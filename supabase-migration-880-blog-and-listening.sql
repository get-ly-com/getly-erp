-- 880: Blog publishing for SEO (Marketing, /saas/marketing/blog) and social listening (Social, /saas/social/listening).
-- Rounds 8-9, items 880 and 881. Both are built in this one file; migration number 881 is left unused.
--
-- PART 1, BLOG
-- Tables: marketing.blog_settings (one per company: the public address /blog/<slug>, a title and intro, on or off)
--         marketing.blog_posts (title, slug, excerpt, body_html from the docs editor, cover image link and alt text,
--         author, category, tags, SEO title and description, status draft / scheduled / published, publish_at).
-- Body: written with the knowledge base editor (components/DocsEditor), which keeps simple formatting only. The page
-- cleans it in the browser, this file strips scripts, styles, frames and event attributes again on save
-- (marketing.blog_clean), and the public pages clean it once more on the server before they render it.
-- A post is live when status = 'published' and published_at <= now(), or status = 'scheduled' and publish_at <= now()
-- (marketing.blog_live). So a scheduled post shows on time even between cron runs. The cron
-- marketing.blog_publish_due() (every 5 minutes, 'marketing-blog-publish') flips due posts to published and rings the
-- bell for the author.
-- Public (anon): marketing.blog_public(p_blog, p_filters), marketing.blog_public_post(p_blog, p_post),
--   marketing.blog_feed(p_blog) for RSS, marketing.blog_sitemap(p_blog). Every one returns live posts only and only
--   their public fields. Drafts, future scheduled posts and switched-off blogs return 'Not found'.
-- Staff: marketing.blog_overview, blog_post, blog_save, blog_set_status, blog_delete, blog_save_settings.
--
-- PART 2, SOCIAL LISTENING
-- What the connectors give (lib/socialNetworks.ts): Facebook and Instagram comments on the posts Get-ly published,
-- LinkedIn comments on those posts, X mentions of the account (Basic tier or higher). All of it already lands in
-- social.inbox_items through /api/social/sync. No connector does a public keyword search (X recent search, Instagram
-- hashtag search and Meta public page search are not built and need extra API access), so the monitors run over the
-- inbox: synced comments and mentions plus anything staff add by hand (social.save_inbox_item, kind 'mention').
-- Tables: social.listen_monitors (brand, keyword or competitor; terms, exclusions, networks, kinds, alert setting,
--         who to alert), social.listen_matches (one row per monitor and inbox item, with a rough tone).
-- Matching: whole word, case-insensitive, on the message text and the author's name. A new monitor or changed terms
-- look back 30 days without alerting. Tone is a small word list (positive / neutral / negative), a rough guide only.
-- Alerts: crm.notifications (the bell) per monitor per scan, 'all' new matches or 'negative' only, to the chosen
-- people (or the monitor's creator). Cron social.listen_cron() every 10 minutes ('social-listening').
-- Staff: social.listen_overview, listen_list, listen_save, listen_delete, listen_scan_now, listen_mark.

-- ============================================================ PART 1: blog tables
CREATE TABLE IF NOT EXISTS marketing.blog_settings (
  tenant_id uuid PRIMARY KEY REFERENCES public.tenants(id) ON DELETE CASCADE,
  slug text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$'),
  title text CHECK (title IS NULL OR length(title) <= 120),
  intro text CHECK (intro IS NULL OR length(intro) <= 500),
  is_on boolean NOT NULL DEFAULT true,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL
);

CREATE TABLE IF NOT EXISTS marketing.blog_posts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title text NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 200),
  slug text NOT NULL CHECK (slug ~ '^[a-z0-9]([a-z0-9-]{0,118}[a-z0-9])?$'),
  excerpt text CHECK (excerpt IS NULL OR length(excerpt) <= 400),
  body_html text NOT NULL DEFAULT '' CHECK (length(body_html) <= 200000),
  cover_url text CHECK (cover_url IS NULL OR marketing.is_web_link(cover_url)),
  cover_alt text CHECK (cover_alt IS NULL OR length(cover_alt) <= 200),
  author_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  category text CHECK (category IS NULL OR length(category) <= 60),
  tags text[] NOT NULL DEFAULT '{}',
  seo_title text CHECK (seo_title IS NULL OR length(seo_title) <= 70),
  seo_description text CHECK (seo_description IS NULL OR length(seo_description) <= 170),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'scheduled', 'published')),
  publish_at timestamptz,
  published_at timestamptz,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, slug),
  CHECK (status <> 'scheduled' OR publish_at IS NOT NULL),
  CHECK (cardinality(tags) <= 10)
);
CREATE INDEX IF NOT EXISTS idx_blog_posts_tenant_status ON marketing.blog_posts (tenant_id, status, published_at DESC);
CREATE INDEX IF NOT EXISTS idx_blog_posts_due ON marketing.blog_posts (publish_at) WHERE status = 'scheduled';
CREATE INDEX IF NOT EXISTS idx_blog_posts_author ON marketing.blog_posts (author_id);
CREATE INDEX IF NOT EXISTS idx_blog_posts_created_by ON marketing.blog_posts (created_by);
CREATE INDEX IF NOT EXISTS idx_blog_posts_updated_by ON marketing.blog_posts (updated_by);
CREATE INDEX IF NOT EXISTS idx_blog_settings_updated_by ON marketing.blog_settings (updated_by);

ALTER TABLE marketing.blog_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.blog_posts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON marketing.blog_settings, marketing.blog_posts FROM anon;
GRANT SELECT ON marketing.blog_settings, marketing.blog_posts TO authenticated;
DROP POLICY IF EXISTS tenant_rows ON marketing.blog_settings;
CREATE POLICY tenant_rows ON marketing.blog_settings FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));
DROP POLICY IF EXISTS tenant_rows ON marketing.blog_posts;
CREATE POLICY tenant_rows ON marketing.blog_posts FOR SELECT TO authenticated USING (marketing.is_member(tenant_id));

-- ============================================================ blog helpers
-- Second line of defence: the editor already keeps simple tags only
CREATE OR REPLACE FUNCTION marketing.blog_clean(p_html text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT regexp_replace(regexp_replace(regexp_replace(regexp_replace(coalesce(p_html, ''),
    '<(script|style|iframe|object|embed|form|template|svg|math)\y[^>]*>.*?</\1\s*>', '', 'gis'),
    '<(script|style|iframe|object|embed|form|input|button|textarea|select|link|meta|base|template|svg|math)\y[^>]*>', '', 'gi'),
    '\s(on[a-z]+|style|srcdoc|formaction)\s*=\s*("[^"]*"|''[^'']*''|[^\s>]+)', '', 'gi'),
    '(href|src)\s*=\s*("|'')?\s*(javascript|data|vbscript):', '\1=\2#', 'gi');
$$;

CREATE OR REPLACE FUNCTION marketing.blog_slugify(p_text text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT left(btrim(regexp_replace(lower(coalesce(p_text, '')), '[^a-z0-9]+', '-', 'g'), '-'), 120);
$$;

CREATE OR REPLACE FUNCTION marketing.blog_live(p marketing.blog_posts)
RETURNS boolean LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT (p.status = 'published' AND coalesce(p.published_at, p.created_at) <= now())
      OR (p.status = 'scheduled' AND p.publish_at <= now());
$$;

CREATE OR REPLACE FUNCTION marketing.blog_when(p marketing.blog_posts)
RETURNS timestamptz LANGUAGE sql STABLE SET search_path = ''
AS $$
  SELECT CASE WHEN p.status = 'scheduled' THEN p.publish_at ELSE coalesce(p.published_at, p.publish_at, p.created_at) END;
$$;

-- A free public address for a company's blog: the shop's or careers page's address if free, else the company name
CREATE OR REPLACE FUNCTION marketing.blog_suggest_slug(p_tenant uuid)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_base text; v_try text; n int := 1;
BEGIN
  SELECT s.slug INTO v_base FROM commerce.settings s WHERE s.tenant_id = p_tenant AND s.slug IS NOT NULL;
  IF v_base IS NULL THEN SELECT c.slug INTO v_base FROM hr.careers c WHERE c.tenant_id = p_tenant AND c.slug IS NOT NULL LIMIT 1; END IF;
  IF v_base IS NULL OR v_base !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN
    v_base := left(btrim(regexp_replace(lower(coalesce(marketing.company_name(p_tenant), '')), '[^a-z0-9]+', '-', 'g'), '-'), 34);
  END IF;
  IF length(v_base) < 3 THEN v_base := 'blog-' || substr(replace(p_tenant::text, '-', ''), 1, 8); END IF;
  v_try := v_base;
  WHILE EXISTS (SELECT 1 FROM marketing.blog_settings WHERE slug = v_try AND tenant_id <> p_tenant) LOOP
    n := n + 1;
    v_try := left(v_base, 34) || '-' || n;
  END LOOP;
  RETURN v_try;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.blog_row(p marketing.blog_posts)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object('id', p.id, 'title', p.title, 'slug', p.slug, 'excerpt', p.excerpt, 'cover_url', p.cover_url,
    'cover_alt', p.cover_alt, 'author_id', p.author_id, 'author', grc.person_name(p.author_id), 'category', p.category,
    'tags', to_jsonb(p.tags), 'seo_title', p.seo_title, 'seo_description', p.seo_description, 'status', p.status,
    'publish_at', p.publish_at, 'published_at', p.published_at, 'live', marketing.blog_live(p), 'date', marketing.blog_when(p),
    'updated_at', p.updated_at, 'created_at', p.created_at, 'words', coalesce(array_length(regexp_split_to_array(nullif(btrim(regexp_replace(p.body_html, '<[^>]*>|&nbsp;', ' ', 'g')), ''), '\s+'), 1), 0));
$$;

-- Public card for a live post (no body)
CREATE OR REPLACE FUNCTION marketing.blog_card(p marketing.blog_posts)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object('slug', p.slug, 'title', p.title, 'excerpt', coalesce(p.excerpt, p.seo_description),
    'cover_url', p.cover_url, 'cover_alt', p.cover_alt, 'author', grc.person_name(p.author_id), 'category', p.category,
    'tags', to_jsonb(p.tags), 'published_at', marketing.blog_when(p), 'updated_at', p.updated_at);
$$;

CREATE OR REPLACE FUNCTION marketing.blog_bell(p marketing.blog_posts, p_title text, p_body text, p_key text)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  SELECT p.tenant_id, u, left(p_title, 200), left(p_body, 1000), '/saas/marketing/blog?id=' || p.id, p_key
  FROM (SELECT DISTINCT unnest(ARRAY[p.author_id, p.created_by]) AS u) x
  WHERE u IS NOT NULL AND u IS DISTINCT FROM auth.uid()
    AND EXISTS (SELECT 1 FROM public.tenant_members m WHERE m.tenant_id = p.tenant_id AND m.user_id = u)
  ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
$$;

-- The open blog, or 'Not found'
CREATE OR REPLACE FUNCTION marketing.blog_open(p_blog text)
RETURNS marketing.blog_settings LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s marketing.blog_settings;
BEGIN
  SELECT * INTO s FROM marketing.blog_settings WHERE slug = lower(coalesce(p_blog, '')) AND is_on;
  IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM public.tenants t WHERE t.id = s.tenant_id AND t.is_active) THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  RETURN s;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.blog_head(s marketing.blog_settings)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object('slug', s.slug, 'company', marketing.company_name(s.tenant_id),
    'title', coalesce(s.title, marketing.company_name(s.tenant_id) || ' blog'), 'intro', s.intro,
    'logo_url', st.logo_url, 'brand_color', st.brand_color)
  FROM (SELECT 1) x LEFT JOIN marketing.settings st ON st.tenant_id = s.tenant_id;
$$;

-- ============================================================ blog staff RPCs
CREATE OR REPLACE FUNCTION marketing.blog_overview(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role text := marketing.ev_role(p_tenant); s marketing.blog_settings;
BEGIN
  SELECT * INTO s FROM marketing.blog_settings WHERE tenant_id = p_tenant;
  RETURN json_build_object(
    'posts', coalesce((SELECT json_agg(marketing.blog_row(p) ORDER BY (p.status = 'draft') DESC, marketing.blog_when(p) DESC)
      FROM marketing.blog_posts p WHERE p.tenant_id = p_tenant), '[]'::json),
    'stats', (SELECT json_build_object(
      'live', count(*) FILTER (WHERE marketing.blog_live(p)),
      'scheduled', count(*) FILTER (WHERE p.status = 'scheduled' AND p.publish_at > now()),
      'drafts', count(*) FILTER (WHERE p.status = 'draft'),
      'last_30', count(*) FILTER (WHERE marketing.blog_live(p) AND marketing.blog_when(p) > now() - interval '30 days'))
      FROM marketing.blog_posts p WHERE p.tenant_id = p_tenant),
    'settings', CASE WHEN s.tenant_id IS NULL THEN NULL ELSE json_build_object('slug', s.slug, 'title', s.title, 'intro', s.intro, 'is_on', s.is_on) END,
    'suggested_slug', CASE WHEN s.tenant_id IS NULL THEN marketing.blog_suggest_slug(p_tenant) ELSE s.slug END,
    'categories', coalesce((SELECT json_agg(DISTINCT p.category) FROM marketing.blog_posts p WHERE p.tenant_id = p_tenant AND p.category IS NOT NULL), '[]'::json),
    'tags', coalesce((SELECT json_agg(DISTINCT t) FROM marketing.blog_posts p, unnest(p.tags) t WHERE p.tenant_id = p_tenant), '[]'::json),
    'people', grc.people(p_tenant),
    'url', accounting.app_url() || '/blog/',
    'can_edit', v_role <> 'viewer',
    'can_manage', v_role IN ('owner', 'admin'));
END;
$$;

CREATE OR REPLACE FUNCTION marketing.blog_post(p_tenant uuid, p_id uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE p marketing.blog_posts; v_role text := marketing.ev_role(p_tenant);
BEGIN
  SELECT * INTO p FROM marketing.blog_posts WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Post not found'; END IF;
  RETURN (marketing.blog_row(p) || jsonb_build_object('body_html', p.body_html, 'created_by_name', grc.person_name(p.created_by),
    'updated_by_name', grc.person_name(p.updated_by), 'can_edit', v_role <> 'viewer', 'can_manage', v_role IN ('owner', 'admin')))::json;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.blog_save(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_title text := btrim(coalesce(p_data->>'title', ''));
  v_slug text := lower(btrim(coalesce(p_data->>'slug', '')));
  v_excerpt text := nullif(btrim(coalesce(p_data->>'excerpt', '')), '');
  v_body text := marketing.blog_clean(p_data->>'body_html');
  v_cover text := nullif(btrim(coalesce(p_data->>'cover_url', '')), '');
  v_alt text := nullif(btrim(coalesce(p_data->>'cover_alt', '')), '');
  v_author uuid := coalesce(nullif(p_data->>'author_id', '')::uuid, auth.uid());
  v_cat text := nullif(btrim(coalesce(p_data->>'category', '')), '');
  v_tags text[];
  v_seo_title text := nullif(btrim(coalesce(p_data->>'seo_title', '')), '');
  v_seo_desc text := nullif(btrim(coalesce(p_data->>'seo_description', '')), '');
  v_status text := coalesce(nullif(p_data->>'status', ''), 'draft');
  v_at timestamptz := nullif(p_data->>'publish_at', '')::timestamptz;
  v_base text;
  n int := 1;
  old marketing.blog_posts;
  p marketing.blog_posts;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  IF p_id IS NOT NULL THEN
    SELECT * INTO old FROM marketing.blog_posts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Post not found'; END IF;
  ELSIF (SELECT count(*) FROM marketing.blog_posts WHERE tenant_id = p_tenant) >= 2000 THEN
    RAISE EXCEPTION 'You have 2000 posts. Delete some to make room.';
  END IF;
  IF length(v_title) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Give the post a title (up to 200 characters)'; END IF;
  IF v_slug = '' THEN v_slug := marketing.blog_slugify(v_title); END IF;
  IF v_slug = '' THEN v_slug := 'post'; END IF;
  IF v_slug !~ '^[a-z0-9]([a-z0-9-]{0,118}[a-z0-9])?$' THEN
    RAISE EXCEPTION 'The web address can use lower case letters, numbers and dashes (up to 120 characters)';
  END IF;
  IF nullif(p_data->>'slug', '') IS NULL THEN
    -- Made from the title: find a free one
    v_base := left(v_slug, 114);
    WHILE EXISTS (SELECT 1 FROM marketing.blog_posts WHERE tenant_id = p_tenant AND slug = v_slug AND id IS DISTINCT FROM p_id) LOOP
      n := n + 1; v_slug := v_base || '-' || n;
    END LOOP;
  ELSIF EXISTS (SELECT 1 FROM marketing.blog_posts WHERE tenant_id = p_tenant AND slug = v_slug AND id IS DISTINCT FROM p_id) THEN
    RAISE EXCEPTION 'Another post already uses that web address. Try another.';
  END IF;
  IF length(v_excerpt) > 400 THEN RAISE EXCEPTION 'Keep the summary under 400 characters'; END IF;
  IF length(v_body) > 200000 THEN RAISE EXCEPTION 'The post is too long. Split it into two posts.'; END IF;
  IF v_cover IS NOT NULL AND NOT marketing.is_web_link(v_cover) THEN RAISE EXCEPTION 'The cover image link should start with https://'; END IF;
  IF length(v_alt) > 200 THEN RAISE EXCEPTION 'Keep the image description under 200 characters'; END IF;
  IF v_cover IS NULL THEN v_alt := NULL; END IF;
  IF v_author IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = v_author) THEN
    RAISE EXCEPTION 'Choose an author from your team';
  END IF;
  IF length(v_cat) > 60 THEN RAISE EXCEPTION 'Keep the category under 60 characters'; END IF;
  SELECT coalesce(array_agg(DISTINCT t ORDER BY t), '{}') INTO v_tags
  FROM (SELECT lower(btrim(x)) AS t FROM jsonb_array_elements_text(coalesce(p_data->'tags', '[]'::jsonb)) x) y WHERE t <> '';
  IF cardinality(v_tags) > 10 THEN RAISE EXCEPTION 'Use up to 10 tags'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_tags) t WHERE length(t) > 40) THEN RAISE EXCEPTION 'Keep each tag under 40 characters'; END IF;
  IF length(v_seo_title) > 70 THEN RAISE EXCEPTION 'Keep the search title under 70 characters'; END IF;
  IF length(v_seo_desc) > 170 THEN RAISE EXCEPTION 'Keep the search description under 170 characters'; END IF;
  IF v_status NOT IN ('draft', 'scheduled', 'published') THEN RAISE EXCEPTION 'Choose draft, scheduled or published'; END IF;
  IF v_status = 'scheduled' THEN
    IF v_at IS NULL THEN RAISE EXCEPTION 'Choose when to publish it'; END IF;
    IF v_at <= now() THEN RAISE EXCEPTION 'Choose a time in the future, or publish it now'; END IF;
    IF v_at > now() + interval '2 years' THEN RAISE EXCEPTION 'Choose a time within the next two years'; END IF;
  END IF;
  IF v_status IN ('scheduled', 'published') AND length(btrim(regexp_replace(v_body, '<[^>]*>|&nbsp;', '', 'g'))) = 0 THEN
    RAISE EXCEPTION 'Write the post before you publish it';
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO marketing.blog_posts (tenant_id, title, slug, excerpt, body_html, cover_url, cover_alt, author_id, category, tags,
      seo_title, seo_description, status, publish_at, published_at, created_by, updated_by)
    VALUES (p_tenant, v_title, v_slug, v_excerpt, v_body, v_cover, v_alt, v_author, v_cat, v_tags, v_seo_title, v_seo_desc,
      v_status, CASE WHEN v_status = 'scheduled' THEN v_at END, CASE WHEN v_status = 'published' THEN now() END, auth.uid(), auth.uid())
    RETURNING * INTO p;
  ELSE
    UPDATE marketing.blog_posts SET title = v_title, slug = v_slug, excerpt = v_excerpt, body_html = v_body, cover_url = v_cover,
      cover_alt = v_alt, author_id = v_author, category = v_cat, tags = v_tags, seo_title = v_seo_title, seo_description = v_seo_desc,
      status = v_status, publish_at = CASE WHEN v_status = 'scheduled' THEN v_at END,
      published_at = CASE WHEN v_status = 'published' THEN coalesce(old.published_at, now()) ELSE old.published_at END,
      updated_by = auth.uid(), updated_at = now()
    WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO p;
  END IF;

  -- The first post switches the blog on at a free address
  IF NOT EXISTS (SELECT 1 FROM marketing.blog_settings WHERE tenant_id = p_tenant) THEN
    INSERT INTO marketing.blog_settings (tenant_id, slug, updated_by) VALUES (p_tenant, marketing.blog_suggest_slug(p_tenant), auth.uid())
    ON CONFLICT (tenant_id) DO NOTHING;
  END IF;
  RETURN marketing.blog_row(p)::json;
END;
$$;

-- Publish now, schedule, or take back to draft
CREATE OR REPLACE FUNCTION marketing.blog_set_status(p_tenant uuid, p_id uuid, p_status text, p_at timestamptz DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE p marketing.blog_posts;
BEGIN
  PERFORM marketing.require_editor(p_tenant);
  SELECT * INTO p FROM marketing.blog_posts WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Post not found'; END IF;
  IF p_status NOT IN ('draft', 'scheduled', 'published') THEN RAISE EXCEPTION 'Choose draft, scheduled or published'; END IF;
  IF p_status IN ('scheduled', 'published') AND length(btrim(regexp_replace(p.body_html, '<[^>]*>|&nbsp;', '', 'g'))) = 0 THEN
    RAISE EXCEPTION 'Write the post before you publish it';
  END IF;
  IF p_status = 'scheduled' THEN
    IF p_at IS NULL OR p_at <= now() THEN RAISE EXCEPTION 'Choose a time in the future, or publish it now'; END IF;
    IF p_at > now() + interval '2 years' THEN RAISE EXCEPTION 'Choose a time within the next two years'; END IF;
    UPDATE marketing.blog_posts SET status = 'scheduled', publish_at = p_at, updated_by = auth.uid(), updated_at = now() WHERE id = p.id RETURNING * INTO p;
  ELSIF p_status = 'published' THEN
    UPDATE marketing.blog_posts SET status = 'published', publish_at = NULL, published_at = coalesce(published_at, now()),
      updated_by = auth.uid(), updated_at = now() WHERE id = p.id RETURNING * INTO p;
  ELSE
    UPDATE marketing.blog_posts SET status = 'draft', publish_at = NULL, updated_by = auth.uid(), updated_at = now() WHERE id = p.id RETURNING * INTO p;
  END IF;
  RETURN marketing.blog_row(p)::json;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.blog_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role text := marketing.ev_role(p_tenant); p marketing.blog_posts;
BEGIN
  SELECT * INTO p FROM marketing.blog_posts WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Post not found'; END IF;
  -- Owners and admins delete any post; an editor can delete a draft they wrote
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin')
    OR (v_role <> 'viewer' AND p.status = 'draft' AND p.published_at IS NULL AND auth.uid() IN (p.created_by, p.author_id)),
    'Only owners and admins can delete posts that have been published');
  DELETE FROM marketing.blog_posts WHERE id = p.id AND tenant_id = p_tenant;
END;
$$;

CREATE OR REPLACE FUNCTION marketing.blog_save_settings(p_tenant uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_role text := marketing.ev_role(p_tenant);
  v_slug text := lower(btrim(coalesce(p_data->>'slug', '')));
  v_title text := nullif(btrim(coalesce(p_data->>'title', '')), '');
  v_intro text := nullif(btrim(coalesce(p_data->>'intro', '')), '');
  v_on boolean := coalesce((p_data->>'is_on')::boolean, true);
  s marketing.blog_settings;
BEGIN
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin'), 'Only owners and admins can change the blog settings');
  IF v_slug !~ '^[a-z0-9][a-z0-9-]{1,38}[a-z0-9]$' THEN
    RAISE EXCEPTION 'The blog address can use lower case letters, numbers and dashes (3 to 40 characters)';
  END IF;
  IF length(v_title) > 120 THEN RAISE EXCEPTION 'Keep the blog title under 120 characters'; END IF;
  IF length(v_intro) > 500 THEN RAISE EXCEPTION 'Keep the introduction under 500 characters'; END IF;
  IF EXISTS (SELECT 1 FROM marketing.blog_settings WHERE slug = v_slug AND tenant_id <> p_tenant) THEN
    RAISE EXCEPTION 'That blog address is taken. Try another.';
  END IF;
  INSERT INTO marketing.blog_settings (tenant_id, slug, title, intro, is_on, updated_by, updated_at)
  VALUES (p_tenant, v_slug, v_title, v_intro, v_on, auth.uid(), now())
  ON CONFLICT (tenant_id) DO UPDATE SET slug = EXCLUDED.slug, title = EXCLUDED.title, intro = EXCLUDED.intro, is_on = EXCLUDED.is_on,
    updated_by = EXCLUDED.updated_by, updated_at = now()
  RETURNING * INTO s;
  RETURN json_build_object('slug', s.slug, 'title', s.title, 'intro', s.intro, 'is_on', s.is_on);
END;
$$;

-- ============================================================ blog public RPCs (anon)
CREATE OR REPLACE FUNCTION marketing.blog_public(p_blog text, p_filters jsonb DEFAULT '{}'::jsonb)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  s marketing.blog_settings := marketing.blog_open(p_blog);
  v_tag text := nullif(lower(btrim(coalesce(p_filters->>'tag', ''))), '');
  v_cat text := nullif(btrim(coalesce(p_filters->>'category', '')), '');
  v_page int := greatest(1, least(500, coalesce(nullif(p_filters->>'page', '')::int, 1)));
  v_size int := 12;
BEGIN
  RETURN json_build_object(
    'blog', marketing.blog_head(s),
    'posts', coalesce((SELECT json_agg(c ORDER BY w DESC) FROM (
      SELECT marketing.blog_card(p) c, marketing.blog_when(p) w FROM marketing.blog_posts p
      WHERE p.tenant_id = s.tenant_id AND marketing.blog_live(p)
        AND (v_tag IS NULL OR v_tag = ANY (p.tags)) AND (v_cat IS NULL OR p.category = v_cat)
      ORDER BY marketing.blog_when(p) DESC OFFSET (v_page - 1) * v_size LIMIT v_size) x), '[]'::json),
    'total', (SELECT count(*) FROM marketing.blog_posts p WHERE p.tenant_id = s.tenant_id AND marketing.blog_live(p)
        AND (v_tag IS NULL OR v_tag = ANY (p.tags)) AND (v_cat IS NULL OR p.category = v_cat)),
    'page', v_page, 'page_size', v_size, 'tag', v_tag, 'category', v_cat,
    'categories', coalesce((SELECT json_agg(json_build_object('name', category, 'count', n) ORDER BY category) FROM (
      SELECT p.category, count(*) n FROM marketing.blog_posts p WHERE p.tenant_id = s.tenant_id AND marketing.blog_live(p) AND p.category IS NOT NULL
      GROUP BY p.category) y), '[]'::json));
END;
$$;

CREATE OR REPLACE FUNCTION marketing.blog_public_post(p_blog text, p_post text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s marketing.blog_settings := marketing.blog_open(p_blog); p marketing.blog_posts;
BEGIN
  SELECT * INTO p FROM marketing.blog_posts WHERE tenant_id = s.tenant_id AND slug = lower(coalesce(p_post, ''));
  IF NOT FOUND OR NOT marketing.blog_live(p) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'blog', marketing.blog_head(s),
    'post', marketing.blog_card(p) || jsonb_build_object('body_html', p.body_html,
      'seo_title', coalesce(p.seo_title, p.title), 'seo_description', coalesce(p.seo_description, p.excerpt)),
    'related', coalesce((SELECT json_agg(c) FROM (
      SELECT marketing.blog_card(r) c FROM marketing.blog_posts r
      WHERE r.tenant_id = s.tenant_id AND r.id <> p.id AND marketing.blog_live(r)
      ORDER BY (r.category IS NOT DISTINCT FROM p.category AND p.category IS NOT NULL) DESC, cardinality(ARRAY(SELECT unnest(r.tags) INTERSECT SELECT unnest(p.tags))) DESC,
        marketing.blog_when(r) DESC LIMIT 3) z), '[]'::json));
END;
$$;

CREATE OR REPLACE FUNCTION marketing.blog_feed(p_blog text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s marketing.blog_settings := marketing.blog_open(p_blog);
BEGIN
  RETURN json_build_object('blog', marketing.blog_head(s),
    'posts', coalesce((SELECT json_agg(c ORDER BY w DESC) FROM (
      SELECT marketing.blog_card(p) || jsonb_build_object('body_html', p.body_html) c, marketing.blog_when(p) w
      FROM marketing.blog_posts p WHERE p.tenant_id = s.tenant_id AND marketing.blog_live(p)
      ORDER BY marketing.blog_when(p) DESC LIMIT 30) x), '[]'::json));
END;
$$;

CREATE OR REPLACE FUNCTION marketing.blog_sitemap(p_blog text)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE s marketing.blog_settings := marketing.blog_open(p_blog);
BEGIN
  RETURN json_build_object('blog', marketing.blog_head(s),
    'posts', coalesce((SELECT json_agg(json_build_object('slug', p.slug, 'updated_at', greatest(p.updated_at, marketing.blog_when(p)),
      'cover_url', p.cover_url, 'title', p.title) ORDER BY marketing.blog_when(p) DESC)
      FROM (SELECT * FROM marketing.blog_posts q WHERE q.tenant_id = s.tenant_id AND marketing.blog_live(q) ORDER BY marketing.blog_when(q) DESC LIMIT 5000) p), '[]'::json));
END;
$$;

-- ============================================================ blog cron
CREATE OR REPLACE FUNCTION marketing.blog_publish_due()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE p marketing.blog_posts; n int := 0;
BEGIN
  FOR p IN SELECT * FROM marketing.blog_posts WHERE status = 'scheduled' AND publish_at <= now() ORDER BY publish_at LIMIT 500 FOR UPDATE SKIP LOCKED LOOP
    UPDATE marketing.blog_posts SET status = 'published', published_at = p.publish_at, publish_at = NULL, updated_at = now()
    WHERE id = p.id AND status = 'scheduled';
    PERFORM marketing.blog_bell(p, 'Your post is live: ' || p.title, 'It went live on your blog as scheduled.', 'blog-live:' || p.id);
    n := n + 1;
  END LOOP;
  RETURN n;
END;
$$;

-- ============================================================ PART 2: listening tables
CREATE TABLE IF NOT EXISTS social.listen_monitors (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  kind text NOT NULL DEFAULT 'brand' CHECK (kind IN ('brand', 'keyword', 'competitor')),
  terms text[] NOT NULL CHECK (cardinality(terms) BETWEEN 1 AND 20),
  exclude text[] NOT NULL DEFAULT '{}' CHECK (cardinality(exclude) <= 20),
  platforms text[] NOT NULL DEFAULT '{}',
  kinds text[] NOT NULL DEFAULT '{}',
  alert text NOT NULL DEFAULT 'all' CHECK (alert IN ('all', 'negative', 'off')),
  notify uuid[] NOT NULL DEFAULT '{}',
  is_active boolean NOT NULL DEFAULT true,
  last_scanned_at timestamptz,
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (platforms <@ ARRAY['x', 'linkedin', 'facebook', 'instagram']::text[]),
  CHECK (kinds <@ ARRAY['comment', 'mention', 'message', 'review']::text[])
);
CREATE INDEX IF NOT EXISTS idx_listen_monitors_tenant ON social.listen_monitors (tenant_id, is_active);
CREATE INDEX IF NOT EXISTS idx_listen_monitors_created_by ON social.listen_monitors (created_by);

CREATE TABLE IF NOT EXISTS social.listen_matches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  monitor_id uuid NOT NULL REFERENCES social.listen_monitors(id) ON DELETE CASCADE,
  item_id uuid NOT NULL REFERENCES social.inbox_items(id) ON DELETE CASCADE,
  term text NOT NULL,
  tone text NOT NULL DEFAULT 'neutral' CHECK (tone IN ('positive', 'neutral', 'negative')),
  score integer NOT NULL DEFAULT 0,
  status text NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'reviewed', 'dismissed')),
  matched_at timestamptz NOT NULL DEFAULT now(),
  reviewed_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  reviewed_at timestamptz,
  UNIQUE (monitor_id, item_id)
);
CREATE INDEX IF NOT EXISTS idx_listen_matches_tenant ON social.listen_matches (tenant_id, matched_at DESC);
CREATE INDEX IF NOT EXISTS idx_listen_matches_item ON social.listen_matches (item_id);
CREATE INDEX IF NOT EXISTS idx_listen_matches_reviewed_by ON social.listen_matches (reviewed_by);
CREATE INDEX IF NOT EXISTS idx_inbox_items_tenant_created ON social.inbox_items (tenant_id, created_at);

ALTER TABLE social.listen_monitors ENABLE ROW LEVEL SECURITY;
ALTER TABLE social.listen_matches ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON social.listen_monitors, social.listen_matches FROM anon;
GRANT SELECT ON social.listen_monitors, social.listen_matches TO authenticated;
DROP POLICY IF EXISTS tenant_rows ON social.listen_monitors;
CREATE POLICY tenant_rows ON social.listen_monitors FOR SELECT TO authenticated USING (social.is_member(tenant_id));
DROP POLICY IF EXISTS tenant_rows ON social.listen_matches;
CREATE POLICY tenant_rows ON social.listen_matches FOR SELECT TO authenticated USING (social.is_member(tenant_id));

-- ============================================================ listening helpers
CREATE OR REPLACE FUNCTION social.listen_has(p_text text, p_term text)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT coalesce(p_term, '') <> '' AND lower(coalesce(p_text, '')) ~ ('(^|[^[:alnum:]_])'
    || regexp_replace(lower(p_term), '([.^$*+?()\[\]{}|\\-])', '\\\1', 'g') || '($|[^[:alnum:]_])');
$$;

-- The first term the text contains, unless it contains an excluded word
CREATE OR REPLACE FUNCTION social.listen_term(m social.listen_monitors, p_text text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT CASE WHEN EXISTS (SELECT 1 FROM unnest(m.exclude) x WHERE social.listen_has(p_text, x)) THEN NULL
    ELSE (SELECT t FROM unnest(m.terms) WITH ORDINALITY u(t, o) WHERE social.listen_has(p_text, t) ORDER BY o LIMIT 1) END;
$$;

-- A rough tone score from a small word list. Positive above zero, negative below.
CREATE OR REPLACE FUNCTION social.listen_score(p_text text)
RETURNS integer LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$
  SELECT (SELECT count(*) FROM regexp_matches(lower(coalesce(p_text, '')),
      '(^|[^a-z])(love|loved|loving|great|amazing|excellent|awesome|fantastic|brilliant|perfect|best|thanks|thank you|recommend|recommended|happy|helpful|superb|wonderful|impressed|lovely|quick|friendly)(?=[^a-z]|$)', 'g'))::int
   - (SELECT count(*) FROM regexp_matches(lower(coalesce(p_text, '')),
      '(^|[^a-z])(bad|terrible|awful|worst|hate|hated|broken|scam|refund|angry|disappointed|disappointing|rude|useless|poor|problem|issue|complaint|complain|never again|waste|late|slow|horrible|unhappy|fail|failed|wrong|fraud|avoid)(?=[^a-z]|$)', 'g'))::int;
$$;

CREATE OR REPLACE FUNCTION social.listen_tone(p_score integer)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = ''
AS $$ SELECT CASE WHEN p_score > 0 THEN 'positive' WHEN p_score < 0 THEN 'negative' ELSE 'neutral' END; $$;

-- Scan one monitor. A first scan (or after the terms change) looks back 30 days and does not alert.
CREATE OR REPLACE FUNCTION social.listen_scan_monitor(p_monitor uuid)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  m social.listen_monitors;
  v_now timestamptz := now();
  v_first boolean;
  v_since timestamptz;
  n int := 0;
  n_neg int := 0;
  v_sample text;
  v_item uuid;
  v_title text;
BEGIN
  SELECT * INTO m FROM social.listen_monitors WHERE id = p_monitor FOR UPDATE SKIP LOCKED;
  IF NOT FOUND OR NOT m.is_active THEN RETURN 0; END IF;
  v_first := m.last_scanned_at IS NULL;
  -- A little overlap catches rows committed late; the unique key stops doubles
  v_since := CASE WHEN v_first THEN v_now - interval '30 days' ELSE m.last_scanned_at - interval '15 minutes' END;

  WITH ins AS (
    INSERT INTO social.listen_matches (tenant_id, monitor_id, item_id, term, tone, score, matched_at)
    SELECT m.tenant_id, m.id, i.id, x.term, social.listen_tone(social.listen_score(i.body)), social.listen_score(i.body), v_now
    FROM social.inbox_items i
    LEFT JOIN social.accounts a ON a.id = i.account_id
    CROSS JOIN LATERAL (SELECT social.listen_term(m, i.body || ' ' || i.author_name) AS term) x
    WHERE i.tenant_id = m.tenant_id AND i.created_at > v_since AND i.created_at <= v_now
      AND (cardinality(m.platforms) = 0 OR a.platform = ANY (m.platforms))
      AND (cardinality(m.kinds) = 0 OR i.kind = ANY (m.kinds))
      AND x.term IS NOT NULL
    ON CONFLICT (monitor_id, item_id) DO NOTHING
    RETURNING tone, item_id
  )
  SELECT count(*), count(*) FILTER (WHERE tone = 'negative'), (array_agg(item_id ORDER BY (tone = 'negative') DESC))[1]
  INTO n, n_neg, v_item FROM ins;
  SELECT left(ii.author_name || ': ' || ii.body, 300) INTO v_sample FROM social.inbox_items ii WHERE ii.id = v_item;

  UPDATE social.listen_monitors SET last_scanned_at = v_now WHERE id = m.id;

  IF NOT v_first AND ((m.alert = 'all' AND n > 0) OR (m.alert = 'negative' AND n_neg > 0)) THEN
    v_title := CASE WHEN m.alert = 'negative'
      THEN n_neg || CASE WHEN n_neg = 1 THEN ' negative mention' ELSE ' negative mentions' END || ' for ' || m.name
      ELSE n || CASE WHEN n = 1 THEN ' new mention' ELSE ' new mentions' END || ' for ' || m.name
        || CASE WHEN n_neg > 0 THEN ' (' || n_neg || ' negative)' ELSE '' END END;
    INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    SELECT m.tenant_id, u, left(v_title, 200), coalesce(v_sample, ''), '/saas/social/listening?monitor=' || m.id,
      'listen:' || m.id || ':' || to_char(v_now AT TIME ZONE 'UTC', 'YYYYMMDDHH24MISS')
    FROM (SELECT DISTINCT unnest(CASE WHEN cardinality(m.notify) > 0 THEN m.notify ELSE ARRAY[m.created_by] END) AS u) r
    WHERE u IS NOT NULL AND u IS DISTINCT FROM auth.uid()
      AND EXISTS (SELECT 1 FROM public.tenant_members tm WHERE tm.tenant_id = m.tenant_id AND tm.user_id = u)
    ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
  END IF;
  RETURN n;
END;
$$;

CREATE OR REPLACE FUNCTION social.listen_cron()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r record; n int := 0;
BEGIN
  FOR r IN SELECT m.id FROM social.listen_monitors m JOIN public.tenants t ON t.id = m.tenant_id AND t.is_active
    WHERE m.is_active ORDER BY m.last_scanned_at NULLS FIRST LIMIT 500 LOOP
    n := n + social.listen_scan_monitor(r.id);
  END LOOP;
  RETURN n;
END;
$$;

CREATE OR REPLACE FUNCTION social.listen_row(m social.listen_monitors)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object('id', m.id, 'name', m.name, 'kind', m.kind, 'terms', to_jsonb(m.terms), 'exclude', to_jsonb(m.exclude),
    'platforms', to_jsonb(m.platforms), 'kinds', to_jsonb(m.kinds), 'alert', m.alert, 'notify', to_jsonb(m.notify),
    'is_active', m.is_active, 'last_scanned_at', m.last_scanned_at, 'created_by', m.created_by, 'created_by_name', grc.person_name(m.created_by),
    'total', count(x.id), 'new', count(x.id) FILTER (WHERE x.status = 'new'),
    'week', count(x.id) FILTER (WHERE i.received_at > now() - interval '7 days'),
    'negative_week', count(x.id) FILTER (WHERE x.tone = 'negative' AND i.received_at > now() - interval '7 days'),
    'positive_week', count(x.id) FILTER (WHERE x.tone = 'positive' AND i.received_at > now() - interval '7 days'),
    'last_match_at', max(i.received_at))
  FROM (SELECT 1) one
  LEFT JOIN social.listen_matches x ON x.monitor_id = m.id AND x.status <> 'dismissed'
  LEFT JOIN social.inbox_items i ON i.id = x.item_id;
$$;

-- ============================================================ listening staff RPCs
CREATE OR REPLACE FUNCTION social.listen_overview(p_tenant uuid)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role text := social.role_in(p_tenant);
BEGIN
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object(
    'monitors', coalesce((SELECT json_agg(social.listen_row(m) ORDER BY m.is_active DESC, m.name) FROM social.listen_monitors m WHERE m.tenant_id = p_tenant), '[]'::json),
    'stats', (SELECT json_build_object(
      'new', count(*) FILTER (WHERE x.status = 'new'),
      'week', count(DISTINCT x.item_id) FILTER (WHERE i.received_at > now() - interval '7 days'),
      'prev_week', count(DISTINCT x.item_id) FILTER (WHERE i.received_at BETWEEN now() - interval '14 days' AND now() - interval '7 days'),
      'negative_week', count(DISTINCT x.item_id) FILTER (WHERE x.tone = 'negative' AND i.received_at > now() - interval '7 days'),
      'positive_week', count(DISTINCT x.item_id) FILTER (WHERE x.tone = 'positive' AND i.received_at > now() - interval '7 days'))
      FROM social.listen_matches x JOIN social.inbox_items i ON i.id = x.item_id WHERE x.tenant_id = p_tenant AND x.status <> 'dismissed'),
    'daily', (SELECT json_agg(coalesce(c, 0) ORDER BY d) FROM generate_series((now() - interval '13 days')::date, now()::date, interval '1 day') d
      LEFT JOIN (SELECT i.received_at::date dd, count(DISTINCT x.item_id) c FROM social.listen_matches x JOIN social.inbox_items i ON i.id = x.item_id
        WHERE x.tenant_id = p_tenant AND x.status <> 'dismissed' AND i.received_at > now() - interval '14 days' GROUP BY 1) g ON g.dd = d::date),
    'sources', json_build_object(
      'accounts', coalesce((SELECT json_agg(json_build_object('platform', a.platform, 'handle', a.handle,
          'connected', c.status = 'connected', 'last_sync_ok_at', c.last_sync_ok_at, 'last_error', c.last_error) ORDER BY a.platform, a.handle)
        FROM social.accounts a LEFT JOIN social.connections c ON c.account_id = a.id WHERE a.tenant_id = p_tenant AND a.is_active), '[]'::json),
      'inbox_30d', (SELECT count(*) FROM social.inbox_items i WHERE i.tenant_id = p_tenant AND i.received_at > now() - interval '30 days')),
    'people', grc.people(p_tenant),
    'can_edit', v_role <> 'viewer',
    'can_manage', v_role IN ('owner', 'admin'));
END;
$$;

CREATE OR REPLACE FUNCTION social.listen_list(p_tenant uuid, p_filters jsonb DEFAULT '{}'::jsonb)
RETURNS json LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_monitor uuid := social.uuid_or_null(p_filters->>'monitor');
  v_tone text := nullif(p_filters->>'tone', '');
  v_status text := coalesce(nullif(p_filters->>'status', ''), 'open');
  v_q text := nullif(btrim(coalesce(p_filters->>'q', '')), '');
  v_limit int := greatest(1, least(200, coalesce(nullif(p_filters->>'limit', '')::int, 100)));
  v_offset int := greatest(0, coalesce(nullif(p_filters->>'offset', '')::int, 0));
BEGIN
  IF NOT social.is_member(p_tenant) THEN RAISE EXCEPTION 'Not found'; END IF;
  RETURN json_build_object('rows', coalesce((SELECT json_agg(r ORDER BY (r->>'received_at') DESC) FROM (
    SELECT jsonb_build_object('id', x.id, 'monitor_id', x.monitor_id, 'monitor', m.name, 'term', x.term, 'tone', x.tone, 'score', x.score,
      'status', x.status, 'matched_at', x.matched_at, 'reviewed_by', grc.person_name(x.reviewed_by),
      'item_id', i.id, 'kind', i.kind, 'author_name', i.author_name, 'body', i.body, 'link_url', i.link_url, 'received_at', i.received_at,
      'inbox_status', i.status, 'platform', a.platform, 'handle', a.handle) r
    FROM social.listen_matches x
    JOIN social.listen_monitors m ON m.id = x.monitor_id
    JOIN social.inbox_items i ON i.id = x.item_id
    LEFT JOIN social.accounts a ON a.id = i.account_id
    WHERE x.tenant_id = p_tenant
      AND (v_monitor IS NULL OR x.monitor_id = v_monitor)
      AND (v_tone IS NULL OR x.tone = v_tone)
      AND (CASE v_status WHEN 'open' THEN x.status <> 'dismissed' WHEN 'all' THEN true ELSE x.status = v_status END)
      AND (v_q IS NULL OR i.body ILIKE '%' || v_q || '%' OR i.author_name ILIKE '%' || v_q || '%')
    ORDER BY i.received_at DESC OFFSET v_offset LIMIT v_limit) z), '[]'::json));
END;
$$;

CREATE OR REPLACE FUNCTION social.listen_save(p_tenant uuid, p_id uuid, p_data jsonb)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_name text := btrim(coalesce(p_data->>'name', ''));
  v_kind text := coalesce(nullif(p_data->>'kind', ''), 'brand');
  v_terms text[];
  v_exclude text[];
  v_platforms text[];
  v_kinds text[];
  v_alert text := coalesce(nullif(p_data->>'alert', ''), 'all');
  v_notify uuid[];
  v_active boolean := coalesce((p_data->>'is_active')::boolean, true);
  old social.listen_monitors;
  m social.listen_monitors;
BEGIN
  PERFORM social.require_editor(p_tenant);
  IF p_id IS NOT NULL THEN
    SELECT * INTO old FROM social.listen_monitors WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Monitor not found'; END IF;
  ELSIF (SELECT count(*) FROM social.listen_monitors WHERE tenant_id = p_tenant) >= 25 THEN
    RAISE EXCEPTION 'You have 25 monitors. Delete one to add another.';
  END IF;
  IF length(v_name) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Give the monitor a name (up to 80 characters)'; END IF;
  IF v_kind NOT IN ('brand', 'keyword', 'competitor') THEN RAISE EXCEPTION 'Choose brand, keyword or competitor'; END IF;
  SELECT coalesce(array_agg(DISTINCT t), '{}') INTO v_terms
    FROM (SELECT btrim(x) t FROM jsonb_array_elements_text(coalesce(p_data->'terms', '[]'::jsonb)) x) y WHERE t <> '';
  SELECT coalesce(array_agg(DISTINCT t), '{}') INTO v_exclude
    FROM (SELECT btrim(x) t FROM jsonb_array_elements_text(coalesce(p_data->'exclude', '[]'::jsonb)) x) y WHERE t <> '';
  IF cardinality(v_terms) = 0 THEN RAISE EXCEPTION 'Add at least one word or phrase to listen for'; END IF;
  IF cardinality(v_terms) > 20 OR cardinality(v_exclude) > 20 THEN RAISE EXCEPTION 'Use up to 20 words to listen for and 20 to leave out'; END IF;
  IF EXISTS (SELECT 1 FROM unnest(v_terms || v_exclude) t WHERE length(t) NOT BETWEEN 2 AND 60) THEN
    RAISE EXCEPTION 'Each word or phrase should be 2 to 60 characters';
  END IF;
  SELECT coalesce(array_agg(DISTINCT x), '{}') INTO v_platforms FROM jsonb_array_elements_text(coalesce(p_data->'platforms', '[]'::jsonb)) x;
  IF NOT v_platforms <@ ARRAY['x', 'linkedin', 'facebook', 'instagram'] THEN RAISE EXCEPTION 'Choose networks from the list'; END IF;
  SELECT coalesce(array_agg(DISTINCT x), '{}') INTO v_kinds FROM jsonb_array_elements_text(coalesce(p_data->'kinds', '[]'::jsonb)) x;
  IF NOT v_kinds <@ ARRAY['comment', 'mention', 'message', 'review'] THEN RAISE EXCEPTION 'Choose message types from the list'; END IF;
  IF v_alert NOT IN ('all', 'negative', 'off') THEN RAISE EXCEPTION 'Choose when to alert'; END IF;
  SELECT coalesce(array_agg(DISTINCT u), '{}') INTO v_notify
    FROM (SELECT social.uuid_or_null(x) u FROM jsonb_array_elements_text(coalesce(p_data->'notify', '[]'::jsonb)) x) y WHERE u IS NOT NULL;
  IF EXISTS (SELECT 1 FROM unnest(v_notify) u WHERE NOT EXISTS (SELECT 1 FROM public.tenant_members tm WHERE tm.tenant_id = p_tenant AND tm.user_id = u)) THEN
    RAISE EXCEPTION 'Choose people from your team to alert';
  END IF;

  IF p_id IS NULL THEN
    INSERT INTO social.listen_monitors (tenant_id, name, kind, terms, exclude, platforms, kinds, alert, notify, is_active, created_by)
    VALUES (p_tenant, v_name, v_kind, v_terms, v_exclude, v_platforms, v_kinds, v_alert, v_notify, v_active, auth.uid())
    RETURNING * INTO m;
  ELSE
    UPDATE social.listen_monitors SET name = v_name, kind = v_kind, terms = v_terms, exclude = v_exclude, platforms = v_platforms,
      kinds = v_kinds, alert = v_alert, notify = v_notify, is_active = v_active, updated_at = now(),
      -- Changed what it listens for: look back again (quietly)
      last_scanned_at = CASE WHEN old.terms IS DISTINCT FROM v_terms OR old.exclude IS DISTINCT FROM v_exclude
        OR old.platforms IS DISTINCT FROM v_platforms OR old.kinds IS DISTINCT FROM v_kinds THEN NULL ELSE old.last_scanned_at END
    WHERE id = p_id AND tenant_id = p_tenant RETURNING * INTO m;
    IF m.last_scanned_at IS NULL THEN
      DELETE FROM social.listen_matches WHERE monitor_id = m.id AND tenant_id = p_tenant AND status = 'new';
    END IF;
  END IF;
  IF m.is_active THEN PERFORM social.listen_scan_monitor(m.id); END IF;
  SELECT * INTO m FROM social.listen_monitors WHERE id = m.id;
  RETURN social.listen_row(m)::json;
END;
$$;

CREATE OR REPLACE FUNCTION social.listen_delete(p_tenant uuid, p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_role text := social.role_in(p_tenant); m social.listen_monitors;
BEGIN
  IF v_role IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT * INTO m FROM social.listen_monitors WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Monitor not found'; END IF;
  PERFORM access.check(p_tenant, true, v_role IN ('owner', 'admin') OR (v_role <> 'viewer' AND m.created_by = auth.uid()),
    'Only owners, admins and the person who set it up can delete a monitor');
  -- The inbox messages stay; only this monitor and its matches go
  DELETE FROM social.listen_monitors WHERE id = m.id AND tenant_id = p_tenant;
END;
$$;

CREATE OR REPLACE FUNCTION social.listen_scan_now(p_tenant uuid, p_id uuid DEFAULT NULL)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r record; n int := 0;
BEGIN
  PERFORM social.require_editor(p_tenant);
  FOR r IN SELECT id FROM social.listen_monitors WHERE tenant_id = p_tenant AND is_active AND (p_id IS NULL OR id = p_id) LOOP
    n := n + social.listen_scan_monitor(r.id);
  END LOOP;
  RETURN json_build_object('found', n);
END;
$$;

CREATE OR REPLACE FUNCTION social.listen_mark(p_tenant uuid, p_ids uuid[], p_status text)
RETURNS json LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE n int;
BEGIN
  PERFORM social.require_editor(p_tenant);
  IF p_status NOT IN ('new', 'reviewed', 'dismissed') THEN RAISE EXCEPTION 'Choose new, reviewed or dismissed'; END IF;
  IF cardinality(coalesce(p_ids, '{}')) = 0 OR cardinality(p_ids) > 500 THEN RAISE EXCEPTION 'Choose 1 to 500 mentions'; END IF;
  UPDATE social.listen_matches SET status = p_status,
    reviewed_by = CASE WHEN p_status = 'new' THEN NULL ELSE auth.uid() END,
    reviewed_at = CASE WHEN p_status = 'new' THEN NULL ELSE now() END
  WHERE tenant_id = p_tenant AND id = ANY (p_ids);
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN json_build_object('updated', n);
END;
$$;

-- ============================================================ grants
REVOKE ALL ON FUNCTION marketing.blog_clean(text), marketing.blog_slugify(text), marketing.blog_live(marketing.blog_posts),
  marketing.blog_when(marketing.blog_posts), marketing.blog_suggest_slug(uuid), marketing.blog_row(marketing.blog_posts),
  marketing.blog_card(marketing.blog_posts), marketing.blog_bell(marketing.blog_posts, text, text, text), marketing.blog_open(text),
  marketing.blog_head(marketing.blog_settings), marketing.blog_publish_due() FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION marketing.blog_overview(uuid), marketing.blog_post(uuid, uuid), marketing.blog_save(uuid, uuid, jsonb),
  marketing.blog_set_status(uuid, uuid, text, timestamptz), marketing.blog_delete(uuid, uuid), marketing.blog_save_settings(uuid, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION marketing.blog_overview(uuid), marketing.blog_post(uuid, uuid), marketing.blog_save(uuid, uuid, jsonb),
  marketing.blog_set_status(uuid, uuid, text, timestamptz), marketing.blog_delete(uuid, uuid), marketing.blog_save_settings(uuid, jsonb) TO authenticated;
REVOKE ALL ON FUNCTION marketing.blog_public(text, jsonb), marketing.blog_public_post(text, text), marketing.blog_feed(text), marketing.blog_sitemap(text) FROM public;
GRANT EXECUTE ON FUNCTION marketing.blog_public(text, jsonb), marketing.blog_public_post(text, text), marketing.blog_feed(text), marketing.blog_sitemap(text) TO anon, authenticated;

REVOKE ALL ON FUNCTION social.listen_has(text, text), social.listen_term(social.listen_monitors, text), social.listen_score(text),
  social.listen_tone(integer), social.listen_scan_monitor(uuid), social.listen_cron(), social.listen_row(social.listen_monitors) FROM public, anon, authenticated;
REVOKE ALL ON FUNCTION social.listen_overview(uuid), social.listen_list(uuid, jsonb), social.listen_save(uuid, uuid, jsonb),
  social.listen_delete(uuid, uuid), social.listen_scan_now(uuid, uuid), social.listen_mark(uuid, uuid[], text) FROM public, anon;
GRANT EXECUTE ON FUNCTION social.listen_overview(uuid), social.listen_list(uuid, jsonb), social.listen_save(uuid, uuid, jsonb),
  social.listen_delete(uuid, uuid), social.listen_scan_now(uuid, uuid), social.listen_mark(uuid, uuid[], text) TO authenticated;

-- ============================================================ cron
SELECT cron.unschedule('marketing-blog-publish') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'marketing-blog-publish');
SELECT cron.schedule('marketing-blog-publish', '*/5 * * * *', 'SELECT marketing.blog_publish_due()');
SELECT cron.unschedule('social-listening') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'social-listening');
SELECT cron.schedule('social-listening', '*/10 * * * *', 'SELECT social.listen_cron()');
