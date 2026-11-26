-- 620: core.find_industry understands full sentences.
-- "Artisan sourdough bakery and cafe in Manchester" used to return nothing because the whole
-- sentence was compared to each type name. Now the text is split into words, filler words and
-- place names are dropped, each word is reduced to a simple stem (bakeries -> bakery,
-- forwarder/forwarding -> forward), and types are ranked by how many of the words hit their
-- name (strong) or their keyword list (weaker). The old whole-text score is kept, so short
-- inputs like "bakery" rank the same as before. Signature and return shape are unchanged.

CREATE OR REPLACE FUNCTION core.industry_stem(p_word text)
RETURNS text LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path TO '' AS $$
  SELECT CASE
    WHEN length(w) <= 3 THEN w
    WHEN w ~ 'ies$' THEN regexp_replace(w, 'ies$', 'y')
    WHEN w ~ 'ing$' AND length(w) > 5 THEN regexp_replace(w, 'ing$', '')
    WHEN w ~ 'ers$' AND length(w) > 5 THEN regexp_replace(w, 'ers$', '')
    WHEN w ~ 'er$'  AND length(w) > 5 THEN regexp_replace(w, 'er$', '')
    WHEN w ~ '(ss|us|is)$' THEN w
    WHEN w ~ '(ches|shes|xes|sses)$' THEN regexp_replace(w, 'es$', '')
    WHEN w ~ 's$' THEN regexp_replace(w, 's$', '')
    ELSE w END
  FROM (SELECT lower(coalesce(p_word, '')) AS w) x;
$$;

CREATE OR REPLACE FUNCTION core.find_industry(p_text text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
  WITH q AS (SELECT lower(btrim(coalesce(p_text, ''))) AS t, coalesce(p_text, '') AS raw),
  -- Capitalised words after "in / from / serving / near / based in ..." are places ("in New York")
  places AS (
    SELECT DISTINCT lower(w) AS w
    FROM q, regexp_matches(q.raw, '\m(?:in|from|serving|near|across|around|throughout|covering|at)\s+((?:[A-Z][[:alpha:]''-]*\s*)+)', 'g') m,
      regexp_split_to_table(m[1], '\s+') w
    WHERE w <> ''
    UNION
    SELECT unnest(ARRAY['london','manchester','birmingham','leeds','glasgow','edinburgh','bristol','liverpool','dublin','paris',
      'berlin','madrid','lisbon','rome','amsterdam','dubai','abu','dhabi','riyadh','jeddah','doha','karachi','lahore','islamabad',
      'delhi','mumbai','bangalore','toronto','vancouver','sydney','melbourne','auckland','york','texas','california','florida',
      'chicago','boston','singapore','nairobi','lagos','cairo','istanbul','uk','usa','uae','england','scotland','wales','ireland',
      'pakistan','india','canada','australia','america','germany','france','spain','italy','portugal','nigeria','kenya',
      'saudi','arabia','qatar','egypt','turkey','city','town','area','region','county','local','nationwide','worldwide','online'])
  ),
  stop AS (
    SELECT unnest(ARRAY['the','and','for','with','our','your','their','are','was','were','has','have','had','who','that','this',
      'which','from','into','onto','over','under','near','across','around','based','serving','serve','serves','offer','offering',
      'offers','provide','providing','provides','provider','specialising','specializing','specialised','specialized','focused',
      'run','runs','running','own','owns','busy','small','large','big','family','independent','local','new','best','top','quality',
      'premium','professional','friendly','we','us','is','an','a','of','in','on','at','to','by','or','as','also','plus','all',
      'aged','company','business','businesses','firm','firms','service','services','shop','shops','store','stores','ltd','limited',
      'llc','inc','group','team','people','customers','clients','client','day','days','year','years','rooms','room','selling',
      'sells','sell','handling','handle','building','make','making','makes','do','does','doing','like','including','international'])
  ),
  toks AS (
    SELECT DISTINCT core.industry_stem(w) AS s
    FROM q, regexp_split_to_table(q.t, '[^[:alnum:]]+') w
    WHERE length(w) >= 3 AND w !~ '^[0-9]+$'
      AND w NOT IN (SELECT w FROM places) AND w NOT IN (SELECT unnest FROM stop)
  ),
  nt AS (SELECT count(*) AS n FROM toks),
  base AS (
    SELECT x.code, x.name, x.level, p.name AS industry, s.name AS sector, coalesce(x.pack, p.pack) AS pack,
      greatest(extensions.similarity(lower(x.name), q.t), extensions.word_similarity(q.t, lower(x.name || ' ' || coalesce(x.words, ''))),
        CASE WHEN lower(x.name) LIKE '%' || q.t || '%' THEN 0.9 ELSE 0 END) AS old_score,
      ARRAY(SELECT DISTINCT core.industry_stem(w) FROM regexp_split_to_table(lower(x.name), '[^[:alnum:]]+') w
            WHERE length(w) >= 3 AND w NOT IN ('and','the','for','with')) AS name_stems,
      ARRAY(SELECT DISTINCT core.industry_stem(w) FROM regexp_split_to_table(lower(coalesce(x.words, '')), '[^[:alnum:]]+') w
            WHERE length(w) >= 3 AND w !~ '^[0-9]+$' AND w NOT IN ('and','the','for','with','naics','nace','isic')) AS word_stems
    FROM core.industry_taxonomy x CROSS JOIN q
    LEFT JOIN core.industry_taxonomy p ON p.code = x.parent
    LEFT JOIN core.industry_taxonomy s ON s.code = p.parent
    WHERE x.level >= 2 AND length(q.t) >= 2),
  c AS (
    SELECT b.*,
      (SELECT count(*) FROM toks WHERE toks.s = ANY(b.name_stems)
         OR (length(toks.s) >= 5 AND EXISTS (SELECT 1 FROM unnest(b.name_stems) ns WHERE length(ns) >= 5 AND left(ns, 5) = left(toks.s, 5)))) AS name_hits,
      (SELECT count(*) FROM toks WHERE toks.s = ANY(b.word_stems)) AS word_hits
    FROM base b),
  scored AS (
    SELECT c.*, greatest(old_score, CASE WHEN nt.n = 0 THEN 0 ELSE
        -- share of the type's own name covered by the text, plus a little for keyword hits
        0.6 * least(1.0, name_hits::numeric / greatest(1, cardinality(name_stems)))
        + 0.15 * least(name_hits, 2) / 2.0
        + 0.2 * least(1.0, word_hits::numeric / greatest(1, least(nt.n, 4)))
      END) AS score
    FROM c CROSS JOIN nt)
  SELECT coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'level', level, 'pack', pack,
      'path', concat_ws(' › ', CASE WHEN level = 3 THEN sector END, industry), 'score', round(score::numeric, 2)) ORDER BY score DESC, level DESC), '[]')
  FROM (SELECT * FROM scored WHERE score > 0.25 ORDER BY score DESC, name_hits DESC, word_hits DESC, level DESC LIMIT 8) z;
$function$;

GRANT EXECUTE ON FUNCTION core.industry_stem(text) TO anon, authenticated, service_role;
