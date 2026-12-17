// Tests for the GET /sync/dashboard route. No real database: a fake supabase-style query builder
// stands in, same pattern used by evidence.test.js, extended to cover two schemas (planning and
// accounting) since this route reads from both.
const test = require('node:test');
const assert = require('node:assert/strict');

function fakeApp() {
  const routes = { get: {} };
  return { get(path, handler) { routes.get[path] = handler; }, routes };
}

function fakeRes() {
  const res = { statusCode: 200, body: null };
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => { res.body = body; return res; };
  return res;
}

// A minimal, chainable, thenable stand-in for the supabase-js query builder.
function fakeQuery(result) {
  const query = {
    select: () => query,
    eq: () => query,
    gte: () => query,
    order: () => query,
    limit: () => query,
    then: (resolve, reject) => Promise.resolve(result).then(resolve, reject),
  };
  return query;
}

function fakeReq({ resultsBySchemaTable = {}, defaultResult = { data: [], error: null }, query = {} } = {}) {
  const calls = [];
  const req = {
    tenantId: 't1',
    query,
    db: {
      schema(schemaName) {
        return {
          from(table) {
            calls.push(`${schemaName}.${table}`);
            const key = `${schemaName}.${table}`;
            const result = resultsBySchemaTable[key] !== undefined ? resultsBySchemaTable[key] : defaultResult;
            return fakeQuery(result);
          },
        };
      },
    },
  };
  return { req, calls };
}

function register(options) {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./sync-dashboard')(app, { sendError });
  const { req, calls } = fakeReq(options);
  return { app, req, calls, sendError };
}

test('GET /sync/dashboard reads jobs, runs, bank feeds and the fx feed log for the caller\'s tenant', async () => {
  const { app, req, calls } = register({
    resultsBySchemaTable: {
      'planning.sync_jobs': { data: [{ id: 'j1', name: 'Orders', connector: 'shopify', entity: 'orders', direction: 'in', active: true }], error: null },
      'planning.sync_runs': { data: [{ job_id: 'j1', status: 'done', queued_at: '2026-12-16T00:00:00Z', written: 4, skipped: 0, failed: 0 }], error: null },
      'accounting.bank_feeds': { data: [{ id: 'b1', provider: 'lean', bank_name: 'ADCB', status: 'connected', last_sync_at: '2026-12-17T00:00:00Z' }], error: null },
      'accounting.fx_feed_log': { data: [{ status: 'ok', trigger_kind: 'scheduled', run_at: '2026-12-16T15:20:00Z', saved: 2 }], error: null },
    },
  });
  const res = fakeRes();
  await app.routes.get['/sync/dashboard'](req, res);

  assert.deepEqual(calls.sort(), ['accounting.bank_feeds', 'accounting.fx_feed_log', 'planning.sync_jobs', 'planning.sync_runs'].sort());
  assert.equal(res.statusCode, 200);
  assert.equal(res.body.generic_sync.jobs[0].name, 'Orders');
  assert.equal(res.body.generic_sync.jobs[0].last_run.status, 'done');
  assert.equal(res.body.bank_feeds.connections[0].bank_name, 'ADCB');
  assert.equal(res.body.fx_feed.last_run.status, 'ok');
});

test('an empty tenant gets a 200 with an empty dashboard, not an error', async () => {
  const { app, req } = register({});
  const res = fakeRes();
  await app.routes.get['/sync/dashboard'](req, res);
  assert.equal(res.statusCode, 200);
  assert.equal(res.body.generic_sync.jobs.length, 0);
  assert.equal(res.body.bank_feeds.connections.length, 0);
  assert.equal(res.body.fx_feed.last_run, null);
});

test('rejects a window_days outside 1..365 before touching the database', async () => {
  const { app, req, calls } = register({ query: { window_days: '9000' } });
  const res = fakeRes();
  await app.routes.get['/sync/dashboard'](req, res);
  assert.equal(res.statusCode, 400);
  assert.equal(calls.length, 0);
});

test('rejects a non-numeric window_days', async () => {
  const { app, req, calls } = register({ query: { window_days: 'soon' } });
  const res = fakeRes();
  await app.routes.get['/sync/dashboard'](req, res);
  assert.equal(res.statusCode, 400);
  assert.equal(calls.length, 0);
});

test('a database error from any of the four reads is forwarded through sendError, not thrown', async () => {
  const { app, req } = register({
    resultsBySchemaTable: {
      'accounting.fx_feed_log': { data: null, error: { message: 'boom' } },
    },
  });
  const res = fakeRes();
  await app.routes.get['/sync/dashboard'](req, res);
  assert.equal(res.statusCode, 400);
  assert.deepEqual(res.body, { error: 'boom' });
});
