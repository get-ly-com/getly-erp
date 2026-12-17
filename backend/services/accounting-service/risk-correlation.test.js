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
  const req = {
    tenantId: 't1',
    db: {
      schema() {
        return {
          rpc: async () => {
            if (rpcError) return { data: null, error: rpcError };
            return { data: rpcResult, error: null };
          }
        };
      }
    }
  };
  return { req };
}

test('GET /risk-correlation returns a labeled grouping, not a statistical result', async () => {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./risk-correlation')(app, { sendError });
  const risks = [
    { id: 'a', ref: 1, category: 'cyber', controls: [] },
    { id: 'b', ref: 2, category: 'cyber', controls: [] }
  ];
  const { req } = fakeReqWith({ rpcResult: { risks } });
  const res = fakeRes();
  await app.routes.get['/risk-correlation'](req, res);
  assert.equal(res.body.statistical, false);
  assert.equal(res.body.shared_category.length, 1);
});

test('a database error on /risk-correlation is forwarded through sendError, not thrown', async () => {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 403).json({ error: error.message }); };
  require('./risk-correlation')(app, { sendError });
  const { req } = fakeReqWith({ rpcError: { code: '42501', message: 'denied' } });
  const res = fakeRes();
  await app.routes.get['/risk-correlation'](req, res);
  assert.equal(res.statusCode, 403);
});
