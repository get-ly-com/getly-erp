-- 4506: "general contractor" and similar searches find building firms.
-- 1) Keywords: the building trades get the words people use for them
--    (general contractor, main contractor, builder, fit-out, refurbishment). The single word
--    'generalcontracting' is the target for the "general/main/building contractor" phrase.
-- 2) Search: common phrases (general/main/building contractor, home/house builder, air conditioning,
--    AC) are read as one meaning and their loose words dropped; a full keyword match can now
--    score up to 0.6 instead of at most 0.2.
-- Otherwise core.find_industry is as in 4505.

UPDATE core.industry_taxonomy SET words = words || ' generalcontracting general contractor main contractor builder fit-out fitout'
WHERE code IN ('construction_5.building_construction.commercial_construction',
               'construction_5.building_construction.residential_construction',
               'construction_5.construction_support.construction_management',
               'construction_5.building_construction')
  AND words NOT LIKE '%generalcontracting%';

UPDATE core.industry_taxonomy SET words = words || ' home builder house builder'
WHERE code = 'construction_5.building_construction.residential_construction' AND words NOT LIKE '%house builder%';

UPDATE core.industry_taxonomy SET words = words || ' refurbishment remodeling remodelling fit-out fitout handyman'
WHERE code = 'construction_5.construction_support.renovation' AND words NOT LIKE '%refurbishment%';

CREATE OR REPLACE FUNCTION core.find_industry(p_text text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  WITH q AS (SELECT lower(btrim(coalesce(p_text, ''))) AS t, coalesce(p_text, '') AS raw),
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
  -- the person who does a trade -> the word the trade's name uses
  syn(f, t) AS (VALUES ('contractor','contracting'),('contractors','contracting'),
    ('electrician','electrical'),('electricians','electrical'),
    ('electrician','contracting'),('electricians','contracting'),('accountant','accounting'),('accountants','accounting'),('dentist','dental'),
    ('dentists','dental'),('lawyer','law'),('lawyers','law'),('solicitor','law'),('solicitors','law'),
    ('builder','construction'),('builders','construction')),
  -- phrases people type that mean one trade; their own words are dropped
  phr(re, adds, drops) AS (VALUES
    ('\m(general|main|building)\s+contract', ARRAY['generalcontracting'], ARRAY['general','main','contractor','contractors','contracting']),
    ('\m(home|house)\s*builder', ARRAY['residential','construction'], ARRAY['home','house','builder','builders']),
    ('\mair[ -]?condition', ARRAY['hvac'], ARRAY['air','conditioning','conditioner','conditioners']),
    ('\m(a/?c|aircon)\M', ARRAY['hvac'], ARRAY[]::text[])),
  hit AS (SELECT phr.* FROM phr, q WHERE q.t ~ phr.re),
  toks AS (
    SELECT DISTINCT core.industry_stem(coalesce(syn.t, w)) AS s
    FROM q, regexp_split_to_table(q.t, '[^[:alnum:]]+') w
    LEFT JOIN syn ON syn.f = w
    WHERE length(w) >= 3 AND w !~ '^[0-9]+$'
      AND w NOT IN (SELECT w FROM places) AND w NOT IN (SELECT unnest FROM stop)
      AND NOT EXISTS (SELECT 1 FROM hit WHERE w = ANY(hit.drops))
    UNION
    SELECT core.industry_stem(a) FROM hit, unnest(hit.adds) a
  ),
  base AS (
    SELECT x.code, x.name, x.level, p.name AS industry, s.name AS sector, coalesce(x.pack, p.pack) AS pack,
      greatest(extensions.similarity(lower(x.name), q.t),
        0.6 * extensions.word_similarity(q.t, lower(x.name || ' ' || coalesce(x.words, ''))),
        CASE WHEN length(q.t) >= 3 AND lower(x.name) LIKE '%' || q.t || '%' THEN 0.9 ELSE 0 END) AS old_score,
      ARRAY(SELECT DISTINCT core.industry_stem(w) FROM regexp_split_to_table(lower(x.name), '[^[:alnum:]]+') w
            WHERE length(w) >= 3 AND w NOT IN ('and','the','for','with')) AS name_stems,
      ARRAY(SELECT DISTINCT core.industry_stem(w) FROM regexp_split_to_table(lower(coalesce(x.words, '')), '[^[:alnum:]]+') w
            WHERE length(w) >= 3 AND w !~ '^[0-9]+$' AND w NOT IN ('and','the','for','with','naics','nace','isic')) AS word_stems
    FROM core.industry_taxonomy x CROSS JOIN q
    LEFT JOIN core.industry_taxonomy p ON p.code = x.parent
    LEFT JOIN core.industry_taxonomy s ON s.code = p.parent
    WHERE x.level >= 2 AND length(q.t) >= 2),
  n AS (SELECT count(*)::numeric AS n FROM base),
  -- how rare each query word is across all trades; unknown words (df 0) carry no weight
  w AS (
    SELECT t.s, ln(1 + n.n / (count(b.code) + 1)) AS idf, count(b.code) AS df
    FROM toks t CROSS JOIN n
    LEFT JOIN base b ON t.s = ANY(b.name_stems) OR t.s = ANY(b.word_stems)
    GROUP BY t.s, n.n),
  wt AS (SELECT coalesce(sum(idf) FILTER (WHERE df > 0), 0) AS total FROM w),
  c AS (
    SELECT b.*,
      (SELECT coalesce(sum(CASE WHEN w.s = ANY(b.name_stems) THEN w.idf
                                WHEN length(w.s) >= 5 AND EXISTS (SELECT 1 FROM unnest(b.name_stems) ns
                                     WHERE length(ns) >= 5 AND left(ns, 5) = left(w.s, 5)) THEN 0.5 * w.idf
                                ELSE 0 END), 0) FROM w WHERE w.df > 0) AS name_w,
      (SELECT count(*) FROM w WHERE w.s = ANY(b.name_stems)
         OR (length(w.s) >= 5 AND EXISTS (SELECT 1 FROM unnest(b.name_stems) ns WHERE length(ns) >= 5 AND left(ns, 5) = left(w.s, 5)))) AS name_hits,
      (SELECT coalesce(sum(w.idf), 0) FROM w WHERE w.df > 0 AND w.s = ANY(b.word_stems)) AS word_w,
      (SELECT count(*) FROM w WHERE w.s = ANY(b.word_stems)) AS word_hits
    FROM base b),
  scored AS (
    SELECT c.*, greatest(old_score, CASE WHEN wt.total = 0 THEN 0 ELSE
        0.55 * least(1.0, name_w / wt.total)
        + 0.25 * least(1.0, name_hits::numeric / greatest(1, cardinality(name_stems)))
        + 0.20 * least(1.0, word_w / wt.total)
      END,
      -- a full match on a trade's keywords alone is a fair match too
      CASE WHEN wt.total = 0 THEN 0 ELSE 0.6 * least(1.0, word_w / wt.total) END) AS score
    FROM c CROSS JOIN wt)
  SELECT coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'level', level, 'pack', pack,
      'path', concat_ws(' › ', CASE WHEN level = 3 THEN sector END, industry), 'score', round(score::numeric, 2)) ORDER BY score DESC, level DESC), '[]')
  FROM (SELECT * FROM scored WHERE score > 0.25 ORDER BY score DESC, name_hits DESC, word_hits DESC, level DESC LIMIT 8) z;
$function$;
