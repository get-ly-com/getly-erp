-- 6376: Win/loss analysis support index (crm-service /reports/win-loss).
--
-- Checked against the live database on 2026-12-17 (read-only): crm.deals already has
-- value, source, owner_id, lost_reason (free text), created_at, closed_at and stage_id;
-- crm.stages already has kind ('open' | 'won' | 'lost'); crm.companies already has
-- industry. crm.lost_reasons already holds the tenant's own suggestion list for
-- lost_reason. Nothing needed adding there -- the win/loss report (win-loss-calc.js)
-- reads those columns through the normal PostgREST select and computes win rate,
-- segment breakdowns, sales-cycle averages and ranked lost reasons in JS.
--
-- RLS: no new policy. crm.deals, crm.companies and crm.stages already grant SELECT to
-- every tenant member through the existing access_view/tenant_rows policies, and the
-- only roles that exist on this tenant are owner, admin, accountant and viewer -- all
-- four can already read these tables, which is exactly the set this report is for.
--
-- The only gap: GET /reports/win-loss filters crm.deals on closed_at and tenant_id with
-- no index backing that filter (the existing idx_deals_tenant_stage-style indexes, where
-- present, cover stage/owner lookups, not closed_at). This index is additive only.
--
-- Undo: drop index if exists crm.idx_crm_deals_tenant_closed_at;

create index if not exists idx_crm_deals_tenant_closed_at
  on crm.deals (tenant_id, closed_at)
  where closed_at is not null;
