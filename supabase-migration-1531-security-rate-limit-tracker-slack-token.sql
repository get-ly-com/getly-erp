-- 1531: security audit follow-up (2026-11-24, applied to production the same day)

-- A. Shared rate limit for web routes (needs the e-invoicing server key)
CREATE TABLE IF NOT EXISTS public.srv_rate_buckets (
  bucket text PRIMARY KEY,
  window_start timestamptz NOT NULL,
  hits int NOT NULL DEFAULT 0
);
ALTER TABLE public.srv_rate_buckets ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.srv_rate_buckets FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.srv_rate_hit(p_key text, p_bucket text, p_max int, p_seconds int)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $fn$
DECLARE n int;
BEGIN
  PERFORM einvoice.require_server(p_key, NULL);
  IF p_bucket IS NULL OR length(p_bucket) > 200 OR p_max < 1 OR p_seconds < 1 THEN
    RAISE EXCEPTION 'bad rate limit';
  END IF;
  INSERT INTO public.srv_rate_buckets AS b (bucket, window_start, hits) VALUES (p_bucket, now(), 1)
  ON CONFLICT (bucket) DO UPDATE SET
    window_start = CASE WHEN b.window_start < now() - make_interval(secs => p_seconds) THEN now() ELSE b.window_start END,
    hits = CASE WHEN b.window_start < now() - make_interval(secs => p_seconds) THEN 1 ELSE b.hits + 1 END
  RETURNING hits INTO n;
  RETURN n <= p_max;
END
$fn$;
REVOKE ALL ON FUNCTION public.srv_rate_hit(text, text, int, int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.srv_rate_hit(text, text, int, int) TO anon, authenticated;

-- B. Slack bot token is shared by the company: only owners and admins may read it
DO $$
DECLARE d text;
BEGIN
  d := pg_get_functiondef('planning.link_tokens(uuid,text)'::regprocedure);
  d := regexp_replace(d, 'PERFORM accounting\.require_member\(p_tenant\);\s+r := planning\.link_row',
    'IF p_provider = ''slack'' THEN PERFORM accounting.require_manager(p_tenant); ELSE PERFORM accounting.require_member(p_tenant); END IF; r := planning.link_row');
  IF position('require_manager(p_tenant)' IN d) = 0 THEN RAISE EXCEPTION 'link_tokens patch did not apply'; END IF;
  EXECUTE d;
END $$;

-- C. In-app messages: match on the visitor id only (an email attached to a visitor id no longer unlocks messages)
DO $$
DECLARE d text;
BEGIN
  d := pg_get_functiondef('marketing.inapp_fetch(text,text)'::regprocedure);
  d := regexp_replace(d, 'SELECT email INTO v_email FROM marketing\.behavior_events[^;]*;', 'v_email := NULL;');
  d := regexp_replace(d, 'coalesce\(v_email, p_visitor\)', 'p_visitor', 'g');
  d := regexp_replace(d, 'person_key IN \(p_visitor, coalesce\(v_email, ''''\)\)', 'person_key = p_visitor', 'g');
  IF position('coalesce(v_email' IN d) > 0 OR position('email INTO v_email' IN d) > 0 THEN RAISE EXCEPTION 'inapp_fetch patch incomplete'; END IF;
  EXECUTE d;
END $$;

NOTIFY pgrst, 'reload schema';

-- D. Daily cleanup of the rate limit table (applied with cron.schedule; job 'prune-rate-buckets')
-- SELECT cron.schedule('prune-rate-buckets', '17 3 * * *', $$delete from public.srv_rate_buckets where window_start < now() - interval '1 day'$$);
