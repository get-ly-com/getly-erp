// Route-load smoke test: a fake Express app records every route registered, with no real server
// or database. Confirms sox-dashboard.js wires up its route without throwing, and exercises the
// handler end to end against a fake tenant-scoped query builder.
const test = require('node:test');
const assert = require('node:assert/strict');

function fakeApp() {
  const routes = [];
  const app = {};
  ['get', 'post', 'put', 'delete'].forEach((method) => {
    app[method] = (path, handler) => routes.push({ method, path, handler });
  });
  app.routes = routes;
  return app;
}

// Minimal stand-in for the Supabase-style query builder used elsewhere in this service:
// .select().eq().eq()... resolves to { data, error }. gte/lte are no-ops here (the fake only
// returns one fixed result set); the dashboard's own filtering on dates is what is under test.
function fakeTable(rows) {
  const builder = {
    select: () => builder,
    eq: () => builder,
    gte: () => builder,
    lte: () => builder,
    then: (resolve) => resolve({ data: rows, error: null }),
  };
  return builder;
}

function fakeDb({ controls, runs }) {
  return {
    schema: () => ({
      from: (table) => (table === 'sox_controls' ? fakeTable(controls) : fakeTable(runs)),
    }),
  };
}

test('registerSoxDashboard registers GET /sox-controls/dashboard', () => {
  const app = fakeApp();
  const registerSoxDashboard = require('./sox-dashboard');
  registerSoxDashboard(app, { sendError: () => {} });
  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.deepEqual(paths, ['get /sox-controls/dashboard']);
});

test('the dashboard handler returns an aggregate rollup, not a per-control list', async () => {
  const app = fakeApp();
  const registerSoxDashboard = require('./sox-dashboard');
  registerSoxDashboard(app, { sendError: (res, error) => { throw error; } });

  const controls = [{
    id: 'c1', code: 'R2R-02', name: 'Bank rec reviewed', process: 'Record to report',
    control_type: 'detective', frequency: 'monthly', owner_role: 'Controller', owner_name: null,
    status: 'active', created_at: '2026-01-01T00:00:00Z',
  }];
  const runs = [{ id: 'r1', control_id: 'c1', result: 'pass', tested_at: '2026-11-15T00:00:00Z' }];

  let body;
  const req = { tenantId: 't1', query: {}, db: fakeDb({ controls, runs }) };
  const res = { json: (payload) => { body = payload; } };

  const handler = app.routes[0].handler;
  await handler(req, res);

  assert.equal(body.totals.totalControls, 1);
  assert.ok(body.byCategory);
  assert.ok(body.trend);
  assert.ok(Array.isArray(body.overdueControls));
});

test('a mismatched period_start/period_end pair is rejected as a bad request', async () => {
  const app = fakeApp();
  const registerSoxDashboard = require('./sox-dashboard');
  let sentError = null;
  registerSoxDashboard(app, { sendError: (res, error) => { sentError = error; } });

  const req = { tenantId: 't1', query: { period_start: '2026-10-01' }, db: fakeDb({ controls: [], runs: [] }) };
  const res = { json: () => {} };
  await app.routes[0].handler(req, res);

  assert.ok(sentError);
  assert.equal(sentError.status, 400);
});
