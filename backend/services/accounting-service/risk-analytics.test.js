// Route-layer test for risk-analytics.js, same fake app/req/res harness as
// risk-heatmap.test.js (no network, no database).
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

function fakeReqWith({ rpcResult = null, rpcError = null } = {}) {
  const calls = [];
  const req = {
    tenantId: 't1',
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

test('GET /risk-analytics calls grc.risk_register with just the tenant and returns a rollup', async () => {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./risk-analytics')(app, { sendError });
  const { req, calls } = fakeReqWith({ rpcResult: { risks: [{ id: 'r1', status: 'open', category: 'cyber', treatment: 'mitigate', appetite: null, residual_score: 10 }] } });
  const res = fakeRes();
  await app.routes.get['/risk-analytics'](req, res);
  assert.equal(calls[0].fn, 'risk_register');
  assert.equal(calls[0].rpcParams.p_tenant, 't1');
  assert.equal(res.body.total, 1);
  assert.equal(res.body.point_in_time, true);
});

test('a database error on /risk-analytics is forwarded through sendError, not thrown', async () => {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 403).json({ error: error.message }); };
  require('./risk-analytics')(app, { sendError });
  const { req } = fakeReqWith({ rpcError: { code: '42501', message: 'denied' } });
  const res = fakeRes();
  await app.routes.get['/risk-analytics'](req, res);
  assert.equal(res.statusCode, 403);
});
