-- 6377: Pipeline health scoring (Sales Pipeline gap register item, MEDIUM priority).
--
-- MIGRATION NUMBER NOTE: chosen as 6377, picked to sit after the last file in this branch's
-- sequence (6367_diversity_report_source.sql) and confirmed free against the LIVE database at
-- the time this was written (live migrations run through 6370 in the 6300s band, and well past
-- in other number bands used by other wave batches; 6371-6379 were all unused on live). A sibling
-- agent in this same wave (build/g7-win-loss, crm.deals win/loss analysis) was asked to pick 6376
-- or its own free number; this file does not touch anything that agent is expected to add
-- (no new win/loss tables or functions), so a merge collision should only ever be a migration
-- file-number clash, not a logical one. If 6376 or 6377 turn out already used by the time this
-- merges, renumber this file -- nothing in it depends on the literal number 6377 besides its name.
--
-- WHAT THIS BUILDS ON (read from the live database before writing this; see report):
--   * crm.deals has no separate "is this healthy" concept yet. Pipeline health scoring is new.
--   * crm.stages.rot_days already exists (a per-stage "expected days before this looks stale"
--     number, already used by the live crm.deal_signals function for its own 'stale' flag). This
--     migration does not touch crm.stages or crm.deal_signals; it reads rot_days, same as that
--     function does, for a related but separately-computed "aging past expected stage duration"
--     signal.
--   * crm.deal_history already exists and already has full stage-change history per deal
--     (from_stage_id/to_stage_id/changed_at, plus from_close/to_close captured at the same time a
--     stage changes). This migration does not touch it; the JS calc layer (pipeline-health-calc.js)
--     reads it to detect a close date pushed out more than once.
--     LIMITATION (documented in the JS calc and in the report, not fixable here): from_close/
--     to_close are only ever written when a stage change ALSO happens (see the trigger that writes
--     deal_history -- not part of this migration). A deal whose close date is edited without a
--     stage change leaves no trace in deal_history, so "slipping close date" can undercount pushes
--     for deals that only ever got their close date edited in place. Likewise "stalled" has no true
--     per-deal activity-log table beyond crm.activities + stage_changed_at, so it is a proxy (same
--     proxy crm.deal_signals already uses: greatest(stage_changed_at, last activity touch)), not a
--     dedicated audit trail.
--   * crm.health_settings / crm.health_snapshots already exist, but they score crm.companies
--     (customer health), not crm.deals (pipeline health) -- a different gap item, different grain
--     (company_id, not deal_id). This migration does not touch them. The healthy/at-risk/critical
--     score bands below (70 / 40) intentionally reuse those same two numbers for consistency across
--     the app, but are a new, separate pair of constants in the JS calc, not a read of that table.
--
-- WHAT THIS MIGRATION ADDS: only a snapshot table, because the actual scoring is a deterministic,
-- unit-tested JS calculation (pipeline-health-calc.js) run over data the service already reads with
-- existing RLS (crm.deals, crm.stages, crm.deal_history, crm.activities) -- no new read policy is
-- needed for the live report itself. The one new thing worth persisting is a point-in-time
-- snapshot of that report, so a tenant can see pipeline health trend over time instead of only the
-- live-right-now number. Saving a snapshot is a deliberate action (POST), not automatic.
--
-- Roles: RLS follows the same direct public.tenant_members.role list already used across this
-- migration band (6195 on): owner, admin, accountant, viewer. All four may read snapshots; writing
-- a new snapshot is further restricted (checked inside the function, not by a second RLS policy) to
-- owner/admin/accountant, mirroring deals' own tenant_writes policy (role <> 'viewer').
--
-- Additive only. Undo: drop function crm.save_pipeline_health_snapshot(uuid, jsonb, jsonb);
--                       drop table crm.pipeline_health_snapshots;

create table if not exists crm.pipeline_health_snapshots (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants (id) on delete cascade,
  taken_at timestamptz not null default now(),
  taken_by uuid,
  summary jsonb not null,
  deal_flags jsonb not null default '[]'::jsonb
);

create index if not exists idx_pipeline_health_snapshots_tenant_taken
  on crm.pipeline_health_snapshots (tenant_id, taken_at desc);

alter table crm.pipeline_health_snapshots enable row level security;

drop policy if exists tenant_rows on crm.pipeline_health_snapshots;
create policy tenant_rows on crm.pipeline_health_snapshots for select to authenticated
  using (
    tenant_id in (
      select tenant_id from public.tenant_members
      where user_id = (select auth.uid()) and role in ('owner', 'admin', 'accountant', 'viewer')
    )
  );

-- No insert/update/delete policy: every write goes through this function, which runs as its
-- owner (bypassing RLS) but re-checks the caller's real role itself before writing anything.
-- Snapshots are never edited or deleted through the app, only ever appended.
create or replace function crm.save_pipeline_health_snapshot(p_tenant uuid, p_summary jsonb, p_deal_flags jsonb)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_id uuid;
begin
  if not exists (
    select 1 from public.tenant_members
    where tenant_id = p_tenant and user_id = (select auth.uid()) and role in ('owner', 'admin', 'accountant')
  ) then
    raise exception 'Only owners, admins and accountants can save a pipeline health snapshot' using errcode = '42501';
  end if;

  if p_summary is null or jsonb_typeof(p_summary) <> 'object' then
    raise exception 'summary must be an object';
  end if;
  if p_deal_flags is null or jsonb_typeof(p_deal_flags) <> 'array' then
    raise exception 'deal_flags must be an array';
  end if;

  insert into crm.pipeline_health_snapshots (tenant_id, taken_by, summary, deal_flags)
  values (p_tenant, (select auth.uid()), p_summary, p_deal_flags)
  returning id into v_id;

  return v_id;
end;
$function$;

revoke all on function crm.save_pipeline_health_snapshot(uuid, jsonb, jsonb) from public, anon;
grant execute on function crm.save_pipeline_health_snapshot(uuid, jsonb, jsonb) to authenticated;

notify pgrst, 'reload schema';
