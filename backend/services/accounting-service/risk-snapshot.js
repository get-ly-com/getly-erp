// Risk snapshot history (narrow, honest first step toward "Risk forecasting", gap register
// MEDIUM priority). Backed by grc.risk_snapshots (migration 6432_risk_snapshots.sql) -- one
// row per tenant per day of aggregate risk metrics, nothing more. See risk-snapshot-calc.js
// for why this exists instead of a real forecast: no score-history table exists anywhere
// under grc today, so a trend can only be built going FORWARD from whenever this ships.
//
// POST /risk-snapshots: computes today's (or an explicitly given) aggregate row from the live
// register and upserts it, keyed on (tenant_id, snapshot_date) so calling it twice the same
// day overwrites rather than duplicates. Meant to be called once a day/week by a scheduler;
// calling it more often is harmless (idempotent per day), just redundant.
// GET /risk-trend: returns whatever snapshot rows exist for this tenant, oldest first. No
// extrapolation, no fabricated points -- if there is only one row (or zero), that is exactly
// what comes back.
//
// RLS roles (grc.risk_snapshots, migration 6432): view is owner/admin/accountant/viewer,
// insert/update is owner/admin/accountant -- same shape as every other settings-style table
// in this schema. No delete policy: snapshot history is meant to accumulate, not be edited.
const { buildSnapshotRow } = require('./risk-snapshot-calc');

const SNAPSHOT_FIELDS = 'id, tenant_id, snapshot_date, open_count, high_count, critical_count, '
  + 'outside_appetite_count, avg_residual_score, created_at';

function todayIso() {
  return new Date().toISOString().slice(0, 10);
}

module.exports = function riskSnapshot(app, { sendError }) {
  const grc = (req) => req.db.schema('grc');

  app.post('/risk-snapshots', async (req, res) => {
    try {
      const snapshotDate = (req.body && req.body.snapshot_date) || todayIso();
      const { data: registerData, error: registerError } = await grc(req).rpc('risk_register', { p_tenant: req.tenantId });
      if (registerError) throw registerError;

      const row = buildSnapshotRow(registerData?.risks || [], snapshotDate);
      const { data, error } = await grc(req).from('risk_snapshots')
        .upsert([{ tenant_id: req.tenantId, ...row }], { onConflict: 'tenant_id,snapshot_date' })
        .select(SNAPSHOT_FIELDS);
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/risk-trend', async (req, res) => {
    try {
      const { data, error } = await grc(req).from('risk_snapshots').select(SNAPSHOT_FIELDS)
        .eq('tenant_id', req.tenantId).order('snapshot_date');
      if (error) throw error;
      res.json({
        point_in_time: false,
        snapshots: data || [],
        note: 'Whatever snapshot rows exist, oldest first -- not a forecast. No score history '
          + 'existed before this endpoint shipped, so there is nothing honest to backfill; a '
          + 'usable trend needs a few weeks of these to accumulate going forward.'
      });
    } catch (error) {
      sendError(res, error);
    }
  });
};
