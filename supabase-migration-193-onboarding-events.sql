-- Run after supabase-migration-192.
-- Onboarding funnel: each step reached, research result, modules accepted or rejected and the install
-- tally, so drop-off and time to value can be measured. One row per event; no personal data in data.
CREATE TABLE IF NOT EXISTS public.onboarding_events (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id UUID NOT NULL,
  tenant_id UUID REFERENCES public.tenants(id) ON DELETE CASCADE,
  event TEXT NOT NULL CHECK (length(event) <= 60),
  step TEXT CHECK (length(step) <= 40),
  data JSONB NOT NULL DEFAULT '{}'::jsonb CHECK (pg_column_size(data) < 8000),
  at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS onboarding_events_at ON public.onboarding_events (at DESC);
ALTER TABLE public.onboarding_events ENABLE ROW LEVEL SECURITY;
-- No direct reads or writes; only through the function below (and the service role for reporting)

CREATE OR REPLACE FUNCTION public.log_onboarding_event(p_event TEXT, p_step TEXT DEFAULT NULL, p_tenant UUID DEFAULT NULL, p_data JSONB DEFAULT '{}'::jsonb)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NULL THEN RETURN; END IF;
  INSERT INTO public.onboarding_events (user_id, tenant_id, event, step, data)
  VALUES (auth.uid(),
    CASE WHEN p_tenant IS NOT NULL AND EXISTS (SELECT 1 FROM public.tenant_members WHERE tenant_id = p_tenant AND user_id = auth.uid()) THEN p_tenant END,
    left(p_event, 60), left(p_step, 40), coalesce(p_data, '{}'::jsonb));
END;
$$;
REVOKE ALL ON FUNCTION public.log_onboarding_event(TEXT, TEXT, UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.log_onboarding_event(TEXT, TEXT, UUID, JSONB) TO authenticated;
