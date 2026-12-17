// Route-layer tests for risk-snapshot.js: POST /risk-snapshots (record today's aggregate,
// idempotent per tenant per day via upsert) and GET /risk-trend (read back whatever snapshot
// rows exist -- no extrapolation).
const test = require('node:test');
const assert = require('node:assert/strict');

function fakeApp() {
  const routes = { get: {}, post: {} };
  return {
    get(path, handler) { routes.get[path] = handler; },
    post(path, handler) { routes.post[path] = handler; },
    routes
  };
}

function fakeRes() {
  const res = { statusCode: 200, body: null };
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => { res.body = body; return res; };
  return res;
}

function fakeDb({ rpcResult, rpcError, upsertResult = [{ id: 's1' }], upsertError = null, selectResult = [], selectError = null } = {}) {
  const calls = { rpc: [], upsert: [] };
  return {
    calls,
    schema(name) {
      assert.equal(name, 'grc');
      return {
        rpc: async (fn, params) => {
          calls.rpc.push({ fn, params });
          if (rpcError) return { data: null, error: rpcError };
          return { data: rpcResult, error: null };
        },
        from(table) {
          return {
            upsert(row, options) {
              calls.upsert.push({ table, row, options });
              return {
                select: () => ({ then: (resolve) => resolve(upsertError ? { data: null, error: upsertError } : { data: upsertResult, error: null }) })
              };
            },
            select() {
              const chain = {
                eq: () => chain,
                order: () => chain,
                then: (resolve) => resolve(selectError ? { data: null, error: selectError } : { data: selectResult, error: null })
              };
              return chain;
            }
          };
        }
      };
    }
  };
}

test('POST /risk-snapshots reads the register, computes today\'s row, and upserts it once per tenant per day', async () => {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./risk-snapshot')(app, { sendError });
  const db = fakeDb({ rpcResult: { risks: [{ id: 'r1', status: 'open', residual_score: 12, appetite: null }] } });
  const req = { tenantId: 't1', db, body: { snapshot_date: '2026-12-17' } };
  const res = fakeRes();
  await app.routes.post['/risk-snapshots'](req, res);
  const [upserted] = db.calls.upsert;
  assert.equal(upserted.table, 'risk_snapshots');
  assert.equal(upserted.row[0].tenant_id, 't1');
  assert.equal(upserted.row[0].snapshot_date, '2026-12-17');
  assert.equal(upserted.row[0].open_count, 1);
  assert.equal(upserted.options.onConflict, 'tenant_id,snapshot_date');
});

test('GET /risk-trend returns whatever snapshot rows exist with no fabricated extrapolation', async () => {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./risk-snapshot')(app, { sendError });
  const db = fakeDb({ selectResult: [{ snapshot_date: '2026-12-17', open_count: 2 }] });
  const req = { tenantId: 't1', db };
  const res = fakeRes();
  await app.routes.get['/risk-trend'](req, res);
  assert.equal(res.body.point_in_time, false);
  assert.equal(res.body.snapshots.length, 1);
  assert.match(res.body.note, /forecast/i);
});
