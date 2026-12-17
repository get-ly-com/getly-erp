-- Compensation Planning gap: salary benchmarking API integration framework.
-- Migration 6364.
-- "Salary benchmarking API integration" from the 394-item gap register asked for a live connection
-- to a paid market-pay provider (Radford, Mercer, Payscale, ...). Those need a paid data license this
-- project does not have and is not meant to fabricate - same stance as the tax-authority-connectors
-- framework (migration 6357) and the Stripe/payment gateway integrations elsewhere. What IS built
-- here is the integration FRAMEWORK a real connector would plug into, on top of the comp band system
-- that already exists (comp.grades / comp.bands / comp.positions, migration 146):
--   1. comp.market_data_sources - a provider registry (which provider, how it maps job family/level to
--      your own grades, enabled/disabled, last sync status). credentials_configured is a boolean flag
--      only; no secret value is ever stored here - a real integration would keep the actual API key in
--      a secret manager and flip this flag once it has one.
--   2. comp.benchmarks (already live, migration 146) gains a p90 column alongside its existing
--      p25/p50/p75, so the manually-entered or future-synced market data this framework compares
--      against can carry the fourth percentile the gap register asked for. Nothing else about that
--      table changes: it is still populated by HR admins importing a CSV today, or by a real connector
--      recording synced rows tomorrow - this migration does not touch comp.import_benchmarks,
--      comp.clear_benchmarks or comp.market_view, and does not fabricate any market_data_sources row
--      connected to a live provider.
-- Nothing here calls any market-data provider's API. There is no connector today that can set
-- last_sync_status to anything but 'never_synced' until a person or a future integration writes to
-- it by hand - this is the registry and comparison surface a real sync would write into, not a claim
-- that a live sync exists.
-- The comparison report (grade bands vs. comp.benchmarks, with a configurable over/under-market
-- threshold) is computed in hr-service (market-benchmarking.js / market-benchmarking-calc.js), reading
-- comp.grades, comp.bands and comp.benchmarks directly; it adds a configurable threshold on top of the
-- fixed +-10% the CompBenchmarks.tsx screen already shows, it does not replace that screen or its RPCs.
-- RLS roles: owner, admin, accountant, viewer only (no vendor/external surface here), matching the
-- tax-authority-connectors convention.
-- NOT APPLIED. Live database apply needs the founder's yes. Additive only.

-- ---------------------------------------------------------------------------
-- 1. comp.benchmarks gains p90, alongside its existing p25/p50/p75 (migration 146).
-- ---------------------------------------------------------------------------
ALTER TABLE comp.benchmarks ADD COLUMN IF NOT EXISTS p90 NUMERIC;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'benchmarks_p90_check' AND conrelid = 'comp.benchmarks'::regclass
  ) THEN
    ALTER TABLE comp.benchmarks ADD CONSTRAINT benchmarks_p90_check CHECK (p90 >= 0);
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 2. Market-data-source registry: which provider, how it maps roles to your grades, whether it is
--    enabled, and whether credentials have been configured elsewhere (never a credential value here).
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS comp.market_data_sources (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  provider_name TEXT NOT NULL CHECK (char_length(provider_name) BETWEEN 1 AND 120),
  -- How this source's rows are expected to line up with your own job families/grades:
  --   manual         - an HR admin keys in or CSV-imports rows themselves (the realistic path today)
  --   title_match    - a future connector matches on job title/role text, same as comp.market_view does
  --   custom_mapping - a future connector uses an explicit job-family/level crosswalk it maintains
  mapping_method TEXT NOT NULL DEFAULT 'manual' CHECK (mapping_method IN ('manual', 'title_match', 'custom_mapping')),
  -- Flag only: whether a real API key/credential has been provisioned elsewhere (e.g. a secret
  -- manager). Never a credential value itself.
  credentials_configured BOOLEAN NOT NULL DEFAULT false,
  enabled BOOLEAN NOT NULL DEFAULT false,
  last_sync_status TEXT NOT NULL DEFAULT 'never_synced'
    CHECK (last_sync_status IN ('never_synced', 'pending', 'success', 'failed')),
  last_sync_at TIMESTAMPTZ,
  notes TEXT CHECK (notes IS NULL OR char_length(notes) <= 2000),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, provider_name)
);

CREATE INDEX IF NOT EXISTS market_data_sources_tenant_idx
  ON comp.market_data_sources (tenant_id, enabled);

-- ---------------------------------------------------------------------------
-- 3. Row level security: tenant members only, same four roles as tax-authority-connectors.
--    Viewer can read; owner/admin/accountant can manage; only owner/admin can delete a source.
-- ---------------------------------------------------------------------------
ALTER TABLE comp.market_data_sources ENABLE ROW LEVEL SECURITY;

CREATE POLICY market_data_sources_view ON comp.market_data_sources FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY market_data_sources_insert ON comp.market_data_sources FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY market_data_sources_update ON comp.market_data_sources FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY market_data_sources_delete ON comp.market_data_sources FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin')));

GRANT SELECT, INSERT, UPDATE, DELETE ON comp.market_data_sources TO authenticated;

-- Keep updated_at current.
CREATE OR REPLACE FUNCTION comp.market_data_sources_touch_updated_at()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS c_touch_updated_at ON comp.market_data_sources;
CREATE TRIGGER c_touch_updated_at BEFORE UPDATE ON comp.market_data_sources
  FOR EACH ROW EXECUTE FUNCTION comp.market_data_sources_touch_updated_at();

NOTIFY pgrst, 'reload schema';
