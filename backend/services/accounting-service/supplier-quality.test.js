const test = require('node:test');
const assert = require('node:assert/strict');

const VENDOR = '11111111-1111-1111-1111-111111111111';
const CAPA_ID = '22222222-2222-2222-2222-222222222222';

function fakeApp() {
  const routes = { get: {}, post: {}, put: {}, delete: {} };
  return {
    get(path, handler) { routes.get[path] = handler; },
    post(path, handler) { routes.post[path] = handler; },
    put(path, handler) { routes.put[path] = handler; },
    delete(path, handler) { routes.delete[path] = handler; },
    routes
  };
}

function fakeRes() {
  const res = { statusCode: 200, body: null, ended: false };
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => { res.body = body; return res; };
  res.end = () => { res.ended = true; return res; };
  return res;
}

// A minimal, chainable, thenable stand-in for the supabase-js query builder.
function fakeQuery({ data = null, error = null } = {}, calls) {
  const record = (name, ...args) => { calls.push([name, ...args]); return query; };
  const query = {
    select: (...a) => record('select', ...a),
    eq: (...a) => record('eq', ...a),
    order: (...a) => record('order', ...a),
    insert: (...a) => record('insert', ...a),
    update: (...a) => record('update', ...a),
    delete: (...a) => record('delete'),
    maybeSingle: async () => ({ data, error }),
    single: async () => ({ data, error }),
    then: (resolve, reject) => Promise.resolve({ data, error }).then(resolve, reject)
  };
  return query;
}

function fakeReq({ fromResult = {}, rpcResult = {}, body = {}, params = {}, query = {} } = {}) {
  const calls = { from: [], rpc: [] };
  const req = {
    tenantId: 't1',
    body,
    params,
    query,
    db: {
      schema(name) {
        assert.equal(name, 'accounting');
        return {
          from(table) {
            const tableCalls = [];
            calls.from.push({ table, calls: tableCalls });
            return fakeQuery(fromResult, tableCalls);
          },
          rpc(fn, params) {
            const rpcCalls = [];
            calls.rpc.push({ fn, params, calls: rpcCalls });
            return fakeQuery(rpcResult, rpcCalls);
          }
        };
      }
    }
  };
  return { req, calls };
}

function register(options) {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./supplier-quality')(app, { sendError });
  const { req, calls } = fakeReq(options);
  return { app, req, calls, sendError };
}

// --- CAPAs: list ---

test('GET /supplier-quality/capas lists without a vendor filter by default', async () => {
  const { app, req, calls } = register({ fromResult: { data: [{ id: CAPA_ID }], error: null } });
  const res = fakeRes();
  await app.routes.get['/supplier-quality/capas'](req, res);
  assert.equal(calls.from[0].table, 'supplier_capas');
  assert.deepEqual(res.body, [{ id: CAPA_ID }]);
});

test('GET /supplier-quality/capas rejects an unknown status without querying the database', async () => {
  const { app, req, calls } = register({ query: { status: 'archived' } });
  const res = fakeRes();
  await app.routes.get['/supplier-quality/capas'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('GET /supplier-quality/capas rejects a malformed vendor_id', async () => {
  const { app, req, calls } = register({ query: { vendor_id: 'nope' } });
  const res = fakeRes();
  await app.routes.get['/supplier-quality/capas'](req, res);
  // Building the query object is fine; what matters is it's never awaited (no eq('vendor_id', ...) call).
  assert.ok(!calls.from[0].calls.some((c) => c[0] === 'eq' && c[1] === 'vendor_id'));
  assert.equal(res.statusCode, 400);
});

// --- CAPAs: create ---

test('POST /supplier-quality/capas rejects a missing supplier before touching the database', async () => {
  const { app, req, calls } = register({ body: { title: 'Bad batch' } });
  const res = fakeRes();
  await app.routes.post['/supplier-quality/capas'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /supplier-quality/capas creates a corrective action with a 201', async () => {
  const row = { id: CAPA_ID, vendor_id: VENDOR, title: 'Cracked housings', status: 'open' };
  const { app, req, calls } = register({
    fromResult: { data: row, error: null },
    body: { vendor_id: VENDOR, title: 'Cracked housings', source: 'receiving_rejection' }
  });
  const res = fakeRes();
  await app.routes.post['/supplier-quality/capas'](req, res);
  assert.equal(calls.from[0].table, 'supplier_capas');
  const insertCall = calls.from[0].calls.find((c) => c[0] === 'insert');
  assert.equal(insertCall[1][0].tenant_id, 't1');
  assert.equal(insertCall[1][0].vendor_id, VENDOR);
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, row);
});

// --- CAPAs: update ---

test('PUT /supplier-quality/capas/:id rejects an empty update without touching the database', async () => {
  const { app, req, calls } = register({ params: { id: CAPA_ID }, body: {} });
  const res = fakeRes();
  await app.routes.put['/supplier-quality/capas/:id'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('PUT /supplier-quality/capas/:id returns 404 when nothing matches', async () => {
  const { app, req } = register({ params: { id: CAPA_ID }, body: { status: 'closed' }, fromResult: { data: null, error: null } });
  const res = fakeRes();
  await app.routes.put['/supplier-quality/capas/:id'](req, res);
  assert.equal(res.statusCode, 404);
});

test('PUT /supplier-quality/capas/:id closes a CAPA', async () => {
  const row = { id: CAPA_ID, status: 'closed' };
  const { app, req, calls } = register({ params: { id: CAPA_ID }, body: { status: 'closed' }, fromResult: { data: row, error: null } });
  const res = fakeRes();
  await app.routes.put['/supplier-quality/capas/:id'](req, res);
  const updateCall = calls.from[0].calls.find((c) => c[0] === 'update');
  assert.deepEqual(updateCall[1], { status: 'closed' });
  assert.deepEqual(res.body, row);
});

// --- CAPAs: delete ---

test('DELETE /supplier-quality/capas/:id returns 404 when nothing was deleted', async () => {
  const { app, req } = register({ params: { id: CAPA_ID }, fromResult: { data: [], error: null } });
  const res = fakeRes();
  await app.routes.delete['/supplier-quality/capas/:id'](req, res);
  assert.equal(res.statusCode, 404);
});

test('DELETE /supplier-quality/capas/:id ends with 204 on success', async () => {
  const { app, req } = register({ params: { id: CAPA_ID }, fromResult: { data: [{ id: CAPA_ID }], error: null } });
  const res = fakeRes();
  await app.routes.delete['/supplier-quality/capas/:id'](req, res);
  assert.equal(res.statusCode, 204);
  assert.ok(res.ended);
});

// --- Audits ---

test('POST /supplier-quality/audits rejects a missing audit date', async () => {
  const { app, req, calls } = register({ body: { vendor_id: VENDOR } });
  const res = fakeRes();
  await app.routes.post['/supplier-quality/audits'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /supplier-quality/audits records an audit with a 201', async () => {
  const row = { id: 'a1', vendor_id: VENDOR, result: 'pass' };
  const { app, req, calls } = register({
    fromResult: { data: row, error: null },
    body: { vendor_id: VENDOR, audited_on: '2026-01-01', result: 'pass' }
  });
  const res = fakeRes();
  await app.routes.post['/supplier-quality/audits'](req, res);
  assert.equal(calls.from[0].table, 'supplier_quality_audits');
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, row);
});

test('GET /supplier-quality/audits filters by vendor_id when given', async () => {
  const { app, req, calls } = register({ query: { vendor_id: VENDOR }, fromResult: { data: [], error: null } });
  const res = fakeRes();
  await app.routes.get['/supplier-quality/audits'](req, res);
  const eqCall = calls.from[0].calls.find((c) => c[0] === 'eq' && c[1] === 'vendor_id');
  assert.ok(eqCall);
  assert.equal(eqCall[2], VENDOR);
});

// --- Summary ---

test('GET /supplier-quality/vendors/:id/summary calls the database function with the tenant and vendor', async () => {
  const summary = { vendor_id: VENDOR, open_capas: 2, closed_capas: 5, critical_open_capas: 1 };
  const { app, req, calls } = register({ params: { id: VENDOR }, rpcResult: { data: summary, error: null } });
  const res = fakeRes();
  await app.routes.get['/supplier-quality/vendors/:id/summary'](req, res);
  assert.equal(calls.rpc[0].fn, 'supplier_quality_summary');
  assert.equal(calls.rpc[0].params.p_tenant, 't1');
  assert.equal(calls.rpc[0].params.p_vendor_id, VENDOR);
  assert.deepEqual(res.body, summary);
});

test('GET /supplier-quality/vendors/:id/summary returns zeroed defaults when there is no row yet', async () => {
  const { app, req } = register({ params: { id: VENDOR }, rpcResult: { data: null, error: null } });
  const res = fakeRes();
  await app.routes.get['/supplier-quality/vendors/:id/summary'](req, res);
  assert.equal(res.body.vendor_id, VENDOR);
  assert.equal(res.body.open_capas, 0);
  assert.equal(res.body.returns_value_last_12m, 0);
});

test('GET /supplier-quality/vendors/:id/summary rejects a malformed vendor id before calling the database', async () => {
  const { app, req, calls } = register({ params: { id: 'nope' } });
  const res = fakeRes();
  await app.routes.get['/supplier-quality/vendors/:id/summary'](req, res);
  assert.equal(calls.rpc.length, 0);
  assert.equal(res.statusCode, 400);
});

test('a database error is forwarded through sendError, not thrown', async () => {
  const app = fakeApp();
  const sendError = (res, error) => res.status(error.status || 400).json({ error: error.message });
  require('./supplier-quality')(app, { sendError });
  const { req } = fakeReq({ params: { id: CAPA_ID }, fromResult: { data: null, error: { message: 'boom' } } });
  const res = fakeRes();
  await app.routes.get['/supplier-quality/capas/:id'](req, res);
  assert.equal(res.statusCode, 400);
  assert.deepEqual(res.body, { error: 'boom' });
});
