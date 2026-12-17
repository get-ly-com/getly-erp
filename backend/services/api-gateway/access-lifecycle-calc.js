// Access lifecycle calc (pure functions, no database).
// public.tenant_member_lifecycle_events (migration 6398) records onboarding, role-change and
// offboarding events on public.tenant_members; public.stale_tenant_members reports members whose
// access looks stale. server.js calls those RPCs directly (mirroring the thin wiring in
// accounting-service/sox-controls.js) and uses this module to validate input and format rows for
// the team screen -- the rules live here, same split as sox-control-calc.js.

const EVENT_TYPES = ['member_added', 'role_changed', 'member_removed'];

const DEFAULT_STALE_THRESHOLD_DAYS = 90;
const MIN_STALE_THRESHOLD_DAYS = 1;
const MAX_STALE_THRESHOLD_DAYS = 3650; // ten years: a sanity ceiling, not a realistic setting

// A human-readable line for one lifecycle event row (as returned by public.tenant_member_lifecycle).
const describeLifecycleEvent = (event = {}) => {
  const who = event.email || 'Someone';
  switch (event.event_type) {
    case 'member_added':
      return `${who} joined as ${event.new_role || 'a member'}`;
    case 'role_changed':
      return `${who}'s role changed from ${event.old_role || '?'} to ${event.new_role || '?'}`;
    case 'member_removed':
      return `${who} was removed (was ${event.old_role || 'a member'})`;
    default:
      return 'Unknown access change';
  }
};

// Anything missing, non-integer or out of range falls back to the default rather than erroring --
// this only ever feeds a report threshold, never a security decision.
const parseStaleThresholdDays = (value) => {
  const days = Number(value);
  if (!Number.isFinite(days) || !Number.isInteger(days)) return DEFAULT_STALE_THRESHOLD_DAYS;
  if (days < MIN_STALE_THRESHOLD_DAYS || days > MAX_STALE_THRESHOLD_DAYS) return DEFAULT_STALE_THRESHOLD_DAYS;
  return days;
};

// Takes the raw rows public.stale_tenant_members(p_tenant) returns and ranks them for the "stale
// access" screen: longest-inactive first, ties broken by email. A row with a missing or negative
// days_inactive is dropped rather than thrown, mirroring sox-control-calc.js's rankOverdue.
const rankStale = (rows = []) =>
  rows
    .filter((row) => row?.days_inactive !== null && row?.days_inactive !== undefined)
    .filter((row) => Number.isFinite(Number(row.days_inactive)) && Number(row.days_inactive) >= 0)
    .map((row) => ({ ...row, days_inactive: Number(row.days_inactive) }))
    .sort((a, b) => b.days_inactive - a.days_inactive || String(a.email || '').localeCompare(String(b.email || '')));

module.exports = {
  EVENT_TYPES,
  DEFAULT_STALE_THRESHOLD_DAYS,
  MIN_STALE_THRESHOLD_DAYS,
  MAX_STALE_THRESHOLD_DAYS,
  describeLifecycleEvent,
  parseStaleThresholdDays,
  rankStale,
};
