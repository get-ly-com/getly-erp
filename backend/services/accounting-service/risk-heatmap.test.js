const test = require('node:test');
const assert = require('node:assert/strict');

function fakeApp() {
  const routes = { get: {} };
  return {
    get(path, handler) { routes.get[path] = handler; },
    routes
  };
}

function fakeRes() {
  const res = { statusCode: 200, body: null };
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => { res.body = body; return res; };
  return res;
}

function fakeReqWith({ rpcResult = null, rpcError = null, query = {} } = {}) {
  const calls = [];
  const req = {
    tenantId: 't1',
    query,
    db: {
      schema(name) {
        assert.equal(name, 'grc');
        return {
          rpc: async (fn, rpcParams) => {
            calls.push({ fn, rpcParams });
            if (rpcError) return { data: null, error: rpcError };
            return { data: rpcResult, error: null };
          }
        };
      }
    }
  };
  return { req, calls };
}

function register(rpcOptions) {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./risk-heatmap')(app, { sendError });
  const { req, calls } = fakeReqWith(rpcOptions);
  return { app, req, calls, sendError };
}

test('GET /risk-heatmap calls grc.risk_register with just the tenant', async () => {
  const { app, req, calls } = register({ rpcResult: { risks: [] } });
  const res = fakeRes();
  await app.routes.get['/risk-heatmap'](req, res);
  assert.equal(calls[0].fn, 'risk_register');
  assert.equal(calls[0].rpcParams.p_tenant, 't1');
  assert.equal(res.body.cells.length, 25);
  assert.equal(res.body.total, 0);
});

test('GET /risk-heatmap buckets the risks the database returns into the grid', async () => {
  const risks = [{
    id: 'r1', ref: 101, title: 'Key supplier goes bust', category: 'operational', status: 'open',
    inherent_likelihood: 2, inherent_impact: 3, inherent_score: 6,
    residual_likelihood: 2, residual_impact: 2, residual_score: 4
  }];
  const { app, req } = register({ rpcResult: { risks } });
  const res = fakeRes();
  await app.routes.get['/risk-heatmap'](req, res);
  const cell = res.body.cells.find((c) => c.likelihood === 2 && c.impact === 2);
  assert.equal(cell.count, 1);
  assert.equal(cell.risks[0].ref, 101);
});

test('GET /risk-heatmap honours ?basis=inherent and ?status=all', async () => {
  const risks = [{
    id: 'r1', ref: 102, title: 'Cash runs short', category: 'financial', status: 'closed',
    inherent_likelihood: 3, inherent_impact: 5, inherent_score: 15,
    residual_likelihood: 1, residual_impact: 1, residual_score: 1
  }];
  const { app, req } = register({ rpcResult: { risks }, query: { basis: 'inherent', status: 'all' } });
  const res = fakeRes();
  await app.routes.get['/risk-heatmap'](req, res);
  assert.equal(res.body.basis, 'inherent');
  assert.equal(res.body.status, 'all');
  const cell = res.body.cells.find((c) => c.likelihood === 3 && c.impact === 5);
  assert.equal(cell.count, 1);
  assert.equal(cell.band, 'critical');
});

test('GET /risk-heatmap rejects an unknown ?basis before touching the response shape', async () => {
  const { app, req, calls } = register({ rpcResult: { risks: [] }, query: { basis: 'bogus' } });
  const res = fakeRes();
  await app.routes.get['/risk-heatmap'](req, res);
  assert.equal(calls.length, 1); // the RPC already ran; validation happens on the result
  assert.equal(res.statusCode, 400);
});

test('a database error (e.g. permission denied) is forwarded through sendError, not thrown', async () => {
  const app = fakeApp();
  const sendError = (res, error) => {
    if (error.code === '42501') return res.status(403).json({ error: 'You don’t have access to that' });
    res.status(400).json({ error: error.message });
  };
  require('./risk-heatmap')(app, { sendError });
  const { req } = fakeReqWith({ rpcError: { code: '42501', message: 'denied' } });
  const res = fakeRes();
  await app.routes.get['/risk-heatmap'](req, res);
  assert.equal(res.statusCode, 403);
});
