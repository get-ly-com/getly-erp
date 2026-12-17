-- Gap 394-register item "Risk scenario modeling" (Risk Management, MEDIUM priority).
--
-- What already exists, live, in the grc schema (checked in full before writing this):
--   grc.risks            -- the risk register. inherent_likelihood/impact and residual_likelihood/
--                            impact (1-5 each), with inherent_score/residual_score as GENERATED
--                            (likelihood * impact) columns. treatment (accept/mitigate/transfer/
--                            avoid), appetite (within/outside), status (open/closed).
--   grc.risk_actions      -- action items tied to a risk (title, owner, due_on, done_at) -- these
--                            are *tasks to execute* a treatment, not a comparison of alternative
--                            mitigations and what each would cost/achieve.
--   grc.risk_controls     -- links a risk to an existing control (control_id / compliance_control_id)
--                            that is *already in place* -- an implemented-control register, not a
--                            what-if comparison tool.
--   grc.risk_kris / grc.risk_kri_readings -- leading-indicator metrics with amber/red thresholds,
--                            unrelated to mitigation cost/benefit comparison.
--   grc.risk_appetite     -- per-category max acceptable score, used for the "appetite" flag above.
--
-- Coordination note (wave 9, parallel with build/g9-risk-heatmap which is building risk HEAT MAPS,
-- a different register item, off the same grc.risks likelihood/impact/score columns): that work
-- reads the existing likelihood/impact/score storage and does not touch risk_actions/risk_controls
-- shape. This migration adds one new, additive table only and does not alter grc.risks or any
-- existing risk table, so there is nothing for the two to collide on. Migration number 6392 chosen
-- as the next free number after 6390; g9-risk-heatmap should take 6392 or higher.
--
-- What is genuinely missing, and added by this migration only:
--   Nothing today lets a decision-maker compare *alternative* mitigations for one risk side by side:
--   "if we spend $X on control Y, residual likelihood drops from 4 to 2 -- how does that compare
--   with spending $Z on a different control that only gets it to 3?" grc.risk_actions/risk_controls
--   describe what IS being done; this is a what-if sandbox for what COULD be done, never applied to
--   the risk itself unless someone separately updates grc.risks.residual_likelihood/impact.
--
-- Design, deterministic, no AI/ML:
--   grc.risk_scenarios: one row per hypothetical mitigation scenario for a risk -- name, mitigation
--   description, estimated cost, and the *likelihood/impact that mitigation would leave the risk at*
--   (same 1-5 scale and CHECK bounds as grc.risks, so a scenario score is directly comparable to the
--   risk's own residual_score). score is a GENERATED column, same shape as risks.residual_score.
--   The cost-effectiveness comparison itself (risk reduction vs the risk's current residual score,
--   cost per point of reduction, ranking) is pure arithmetic over this table plus the risk's own
--   residual_likelihood/impact -- computed in the route layer (./risk-scenario-calc.js), not SQL,
--   so the ranking math is unit-testable without a database. No stored function needed here.
--
-- RLS roles are owner, admin, accountant, viewer only (view), owner/admin/accountant (write),
-- owner/admin (delete) -- same shape as grc.vendor_compliance_requirements (migration 6371) and
-- every other settings-style table added this wave.
--
-- Additive only. NOT APPLIED. Live database apply needs the founder's yes.
-- Undo: drop table grc.risk_scenarios;

CREATE TABLE IF NOT EXISTS grc.risk_scenarios (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  risk_id UUID NOT NULL REFERENCES grc.risks(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 200),
  mitigation_description TEXT NOT NULL DEFAULT '' CHECK (char_length(mitigation_description) <= 2000),
  estimated_cost NUMERIC NOT NULL CHECK (estimated_cost >= 0),
  likelihood SMALLINT NOT NULL CHECK (likelihood BETWEEN 1 AND 5),
  impact SMALLINT NOT NULL CHECK (impact BETWEEN 1 AND 5),
  score SMALLINT GENERATED ALWAYS AS (likelihood * impact) STORED,
  status TEXT NOT NULL DEFAULT 'proposed' CHECK (status IN ('proposed', 'approved', 'rejected', 'implemented')),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS risk_scenarios_risk_idx ON grc.risk_scenarios (risk_id);
CREATE INDEX IF NOT EXISTS risk_scenarios_tenant_idx ON grc.risk_scenarios (tenant_id);

ALTER TABLE grc.risk_scenarios ENABLE ROW LEVEL SECURITY;

CREATE POLICY risk_scenarios_view ON grc.risk_scenarios FOR SELECT
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant', 'viewer')));
CREATE POLICY risk_scenarios_insert ON grc.risk_scenarios FOR INSERT
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY risk_scenarios_update ON grc.risk_scenarios FOR UPDATE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')))
  WITH CHECK (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin', 'accountant')));
CREATE POLICY risk_scenarios_delete ON grc.risk_scenarios FOR DELETE
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = auth.uid() AND role IN ('owner', 'admin')));

GRANT SELECT, INSERT, UPDATE, DELETE ON grc.risk_scenarios TO authenticated;

COMMENT ON TABLE grc.risk_scenarios IS
  'What-if mitigation scenarios for a grc.risks row: proposed mitigation, its estimated cost, and the likelihood/impact (1-5) the risk would be left at if applied. Compared against the risk''s own residual score and each other by ./risk-scenario-calc.js (cost per point of risk reduction) -- never auto-applied to grc.risks.';

NOTIFY pgrst, 'reload schema';
