-- 1659: Owner-only approval for the batch 1 agents that prepare tax returns, tax dates and payment orders.
-- Needs 1655 (sensitivity column), 1657 and 1658 (registry rows). Accruals and depreciation stay owner/admin (checked inside their approve functions).
update planning.agent_registry set sensitivity = 'owner'
where key in ('vat_return_prep', 'tax_loose_ends', 'tax_calendar_sync', 'payment_run_prep');
