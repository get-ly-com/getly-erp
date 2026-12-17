// Salary benchmarking integration framework (ERP gap register: "Salary benchmarking API
// integration"). A live connection to a paid market-pay provider (Radford, Mercer, Payscale, ...)
// needs a real data license this project does not have and must not fabricate - same stance as the
// tax-authority-connectors framework in accounting-service. What these routes give the product
// instead is the real, usable surface a connector plugs into:
//   - manage a market-data-source registry (comp.market_data_sources): provider name, how it would
//     map job families/levels to your own comp.grades, enabled/disabled, last-sync status, and a
//     credentials_configured flag (never a credential value)
//   - compare every comp.grades pay band against the market percentiles already stored in
//     comp.benchmarks (populated today by an HR admin importing a CSV via CompBenchmarks.tsx, or in
//     future by a real connector), flagging bands that sit significantly below/above market under a
//     caller-chosen threshold (default +-10%, same default the existing screen shows)
// Nothing below calls a market-data provider's API. POST .../sync-status is where a real connector
// would report back the outcome of an actual sync; until one exists, a person can record it by hand
// after running an import, or it stays never_synced.
//
// Pure validation and the comparison math live in ./market-benchmarking-calc.js. RLS (owner/admin/
// accountant write, viewer read, owner/admin delete) from migration 6364 does the access control;
// req.db is the signed-in user's own client, so every query below still runs under that policy.
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client), as
// hr-service does.
const {
  normalizeSourceInput,
  normalizeSyncStatus,
  normalizeThresholdPct,
  compareBandsToMarket,
} = require('./market-benchmarking-calc');

module.exports = function register(app, { sendError, UUID }) {
  const comp = (req) => req.db.schema('comp');
  const sources = (req) => comp(req).from('market_data_sources');

  const requireId = (value, label) => {
    if (!UUID.test(value || '')) throw Object.assign(new Error(`Choose ${label}`), { status: 400 });
    return value;
  };

  const rows = async (query) => {
    const { data, error } = await query;
    if (error) throw error;
    return data || [];
  };

  // ---------- market-data-source registry ----------

  app.get('/market-benchmarking/sources', async (req, res) => {
    try {
      let query = sources(req).select('*').eq('tenant_id', req.tenantId).order('provider_name');
      if (req.query.enabled !== undefined) query = query.eq('enabled', req.query.enabled === 'true');
      res.json(await rows(query));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/market-benchmarking/sources/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a source');
      const { data, error } = await sources(req).select('*').eq('id', id).eq('tenant_id', req.tenantId).maybeSingle();
      if (error) throw error;
      if (!data) return res.status(404).json({ error: 'Source not found' });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/market-benchmarking/sources', async (req, res) => {
    try {
      const fields = normalizeSourceInput(req.body || {});
      const { data, error } = await sources(req).insert([{ tenant_id: req.tenantId, ...fields }]).select();
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/market-benchmarking/sources/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a source');
      const fields = normalizeSourceInput(req.body || {});
      const { data, error } = await sources(req).update(fields).eq('id', id).eq('tenant_id', req.tenantId).select();
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Source not found' });
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Record the outcome of a sync attempt a real connector would report, or that a person records
  // after running one by hand (e.g. after a CSV import they consider that source's current sync).
  app.post('/market-benchmarking/sources/:id/sync-status', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a source');
      const lastSyncStatus = normalizeSyncStatus(req.body?.last_sync_status);
      const { data, error } = await sources(req)
        .update({ last_sync_status: lastSyncStatus, last_sync_at: new Date().toISOString() })
        .eq('id', id).eq('tenant_id', req.tenantId).select();
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Source not found' });
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/market-benchmarking/sources/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'a source');
      const { data, error } = await sources(req).delete().eq('id', id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data.length) return res.status(404).json({ error: 'Source not found' });
      res.json({ success: true });
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- comparison report: comp.grades bands vs. comp.benchmarks ----------

  // Grade bands vs. stored market percentiles, flagged against a configurable +-threshold_pct
  // (default 10, same default CompBenchmarks.tsx shows). Reads comp.grades/comp.bands/comp.benchmarks
  // directly; does not touch or replace the existing comp.market_view RPC that screen uses.
  app.get('/market-benchmarking/report', async (req, res) => {
    try {
      const thresholdPct = normalizeThresholdPct(req.query.threshold_pct);
      const location = req.query.location ? String(req.query.location).trim() || null : null;

      const [grades, bandRows, benchmarks] = await Promise.all([
        rows(comp(req).from('grades').select('id, code, name, rank').eq('tenant_id', req.tenantId)),
        rows(comp(req).from('bands').select('grade_id, currency, min_amount, mid_amount, max_amount').eq('tenant_id', req.tenantId)),
        rows(comp(req).from('benchmarks').select('role, level, location, currency, p25, p50, p75, p90').eq('tenant_id', req.tenantId)),
      ]);

      const gradeById = new Map(grades.map((g) => [g.id, g]));
      const bands = bandRows
        .filter((b) => gradeById.has(b.grade_id))
        .map((b) => {
          const grade = gradeById.get(b.grade_id);
          return {
            grade_id: b.grade_id, code: grade.code, name: grade.name, currency: b.currency,
            min: b.min_amount, mid: b.mid_amount, max: b.max_amount, rank: grade.rank,
          };
        })
        .sort((a, b) => (a.rank ?? 0) - (b.rank ?? 0));

      res.json(compareBandsToMarket(bands, benchmarks, { thresholdPct, location }));
    } catch (error) {
      sendError(res, error);
    }
  });
};
