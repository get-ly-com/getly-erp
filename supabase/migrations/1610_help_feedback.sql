-- 1610: feedback on Get-ly's own help articles (the Help drawer, migration 892).
--
-- Two signals so platform admins know which help to fix or write next:
--   1. "Was this helpful?" yes/no on each article, with an optional note when it was not. One answer per person per
--      article; answering again changes it, and answering with no choice removes it.
--   2. Searches in the Help drawer that found nothing. Stored only as the lower-cased search text and a count; no user
--      is recorded. The function re-runs the real search and only logs it when that search is empty.
-- Platform admins read both on /dashboard/platform (Help articles tab) via platform_help_feedback(), which needs the
-- same two-factor admin check as every other platform_* call. Clearing a search is written to sysadmin.audit.
-- Like the rest of product help these are not per company, so the functions take no tenant id; they need a signed-in
-- user. Additive only: two new tables and six new functions; nothing existing is changed.

CREATE TABLE IF NOT EXISTS platform.help_feedback (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  article_id uuid NOT NULL REFERENCES platform.help_articles(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  helpful boolean NOT NULL,
  note text CHECK (note IS NULL OR length(note) <= 500),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (article_id, user_id)
);
CREATE INDEX IF NOT EXISTS help_feedback_recent_idx ON platform.help_feedback (updated_at DESC);

CREATE TABLE IF NOT EXISTS platform.help_search_misses (
  query text PRIMARY KEY CHECK (length(query) BETWEEN 2 AND 100),
  hits integer NOT NULL DEFAULT 1 CHECK (hits > 0),
  first_at timestamptz NOT NULL DEFAULT now(),
  last_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS help_search_misses_hits_idx ON platform.help_search_misses (hits DESC, last_at DESC);

ALTER TABLE platform.help_feedback ENABLE ROW LEVEL SECURITY;
ALTER TABLE platform.help_search_misses ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON platform.help_feedback, platform.help_search_misses FROM PUBLIC, anon, authenticated;

-- Save, change or remove (p_helpful null) my answer for one article
CREATE OR REPLACE FUNCTION public.help_feedback_save(p_slug text, p_helpful boolean, p_note text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  me uuid := (SELECT auth.uid());
  v_article uuid;
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT id INTO v_article FROM platform.help_articles WHERE slug = lower(btrim(coalesce(p_slug, ''))) AND published;
  IF v_article IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF length(coalesce(v_note, '')) > 500 THEN RAISE EXCEPTION 'Keep the note under 500 characters' USING ERRCODE = 'P0001'; END IF;

  IF p_helpful IS NULL THEN
    DELETE FROM platform.help_feedback WHERE article_id = v_article AND user_id = me;
    RETURN jsonb_build_object('helpful', NULL, 'note', NULL);
  END IF;

  INSERT INTO platform.help_feedback (article_id, user_id, helpful, note)
  VALUES (v_article, me, p_helpful, v_note)
  ON CONFLICT (article_id, user_id) DO UPDATE SET helpful = excluded.helpful, note = excluded.note, updated_at = now();
  RETURN jsonb_build_object('helpful', p_helpful, 'note', v_note);
END;
$$;

-- My current answer for one article (helpful null when I have not answered)
CREATE OR REPLACE FUNCTION public.help_feedback_mine(p_slug text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  me uuid := (SELECT auth.uid());
  r record;
BEGIN
  IF me IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  SELECT f.helpful, f.note INTO r
  FROM platform.help_feedback f JOIN platform.help_articles a ON a.id = f.article_id
  WHERE a.slug = lower(btrim(coalesce(p_slug, ''))) AND f.user_id = me;
  RETURN jsonb_build_object('helpful', r.helpful, 'note', r.note);
END;
$$;

-- Log a Help search that found nothing. Returns true when it was logged.
CREATE OR REPLACE FUNCTION public.help_search_miss(p_query text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  q text := lower(regexp_replace(btrim(coalesce(p_query, '')), '\s+', ' ', 'g'));
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN RAISE EXCEPTION 'Not found'; END IF;
  IF length(q) < 2 OR length(q) > 100 THEN RETURN false; END IF;
  -- Only a search that really finds nothing is logged
  IF jsonb_array_length(coalesce(public.help_search(q), '[]'::jsonb)) > 0 THEN RETURN false; END IF;
  INSERT INTO platform.help_search_misses (query) VALUES (q)
  ON CONFLICT (query) DO UPDATE SET hits = platform.help_search_misses.hits + 1, last_at = now();
  RETURN true;
END;
$$;

-- Platform admin: what people said about help, and what they searched for and did not find
CREATE OR REPLACE FUNCTION public.platform_help_feedback()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $$
BEGIN
  PERFORM sysadmin.require_admin();
  RETURN jsonb_build_object(
    'articles', coalesce((
      SELECT jsonb_agg(jsonb_build_object('slug', x.slug, 'title', x.title, 'category', x.category,
               'yes', x.yes, 'no', x.no, 'last_at', x.last_at) ORDER BY x.no DESC, x.yes ASC, x.last_at DESC)
      FROM (SELECT a.slug, a.title, a.category,
                   count(*) FILTER (WHERE f.helpful) AS yes, count(*) FILTER (WHERE NOT f.helpful) AS no,
                   max(f.updated_at) AS last_at
            FROM platform.help_feedback f JOIN platform.help_articles a ON a.id = f.article_id
            GROUP BY a.id, a.slug, a.title, a.category) x), '[]'::jsonb),
    'notes', coalesce((
      SELECT jsonb_agg(jsonb_build_object('slug', n.slug, 'title', n.title, 'helpful', n.helpful, 'note', n.note, 'at', n.updated_at)
               ORDER BY n.updated_at DESC)
      FROM (SELECT a.slug, a.title, f.helpful, f.note, f.updated_at
            FROM platform.help_feedback f JOIN platform.help_articles a ON a.id = f.article_id
            WHERE f.note IS NOT NULL ORDER BY f.updated_at DESC LIMIT 30) n), '[]'::jsonb),
    'misses', coalesce((
      SELECT jsonb_agg(jsonb_build_object('query', m.query, 'hits', m.hits, 'first_at', m.first_at, 'last_at', m.last_at)
               ORDER BY m.hits DESC, m.last_at DESC)
      FROM (SELECT * FROM platform.help_search_misses ORDER BY hits DESC, last_at DESC LIMIT 50) m), '[]'::jsonb));
END;
$$;

-- Platform admin: clear a search from the list once it is answered (or is noise). Returns rows removed.
CREATE OR REPLACE FUNCTION public.platform_help_miss_clear(p_query text)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE
  me uuid := sysadmin.require_admin();
  v_query text := lower(btrim(coalesce(p_query, '')));
  n integer;
BEGIN
  DELETE FROM platform.help_search_misses WHERE query = v_query;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n > 0 THEN
    PERFORM sysadmin.log('help_search_miss_cleared', NULL, NULL, jsonb_build_object('query', v_query));
  END IF;
  RETURN n;
END;
$$;

REVOKE ALL ON FUNCTION public.help_feedback_save(text, boolean, text), public.help_feedback_mine(text),
  public.help_search_miss(text), public.platform_help_feedback(), public.platform_help_miss_clear(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.help_feedback_save(text, boolean, text), public.help_feedback_mine(text),
  public.help_search_miss(text), public.platform_help_feedback(), public.platform_help_miss_clear(text) TO authenticated;

NOTIFY pgrst, 'reload schema';
