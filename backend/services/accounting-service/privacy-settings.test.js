// Route tests for privacy-settings.js. No real database: req.db.rpc is a stand-in, the same
// pattern encryption-keys.test.js and mobile-sync.test.js already use.
const test = require('node:test');
const assert = require('node:assert/strict');

function fakeApp() {
  const routes = {};
  return {
    get: (path, fn) => { routes[`get ${path}`] = fn; },
    put: (path, fn) => { routes[`put ${path}`] = fn; },
    routes,
  };
}
function fakeRes() {
  const res = { statusCode: 200, body: null };
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => { res.body = body; return res; };
  return res;
}
function register() {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./privacy-settings')(app, { sendError });
  return app;
}

test('registers GET and PUT /privacy/settings', () => {
  const app = register();
  assert.ok(app.routes['get /privacy/settings']);
  assert.ok(app.routes['put /privacy/settings']);
});

test('GET /privacy/settings calls public.privacy_get with the tenant and returns its result', async () => {
  const app = register();
  const rpcCalls = [];
  const req = {
    tenantId: 't1',
    db: { rpc: async (name, params) => { rpcCalls.push({ name, params }); return { data: { allow_indexing: false, can_change: true }, error: null }; } },
  };
  const res = fakeRes();
  await app.routes['get /privacy/settings'](req, res);
  assert.equal(rpcCalls[0].name, 'privacy_get');
  assert.equal(rpcCalls[0].params.p_tenant, 't1');
  assert.deepEqual(res.body, { allow_indexing: false, can_change: true });
});

test('PUT /privacy/settings rejects an invalid key before touching the database', async () => {
  const app = register();
  let called = false;
  const req = { tenantId: 't1', body: { key: 'nope', value: true }, db: { rpc: async () => { called = true; return { data: null, error: null }; } } };
  const res = fakeRes();
  await app.routes['put /privacy/settings'](req, res);
  assert.equal(called, false);
  assert.equal(res.statusCode, 400);
});

test('PUT /privacy/settings calls public.privacy_set with the key and value', async () => {
  const app = register();
  const rpcCalls = [];
  const req = {
    tenantId: 't1',
    body: { key: 'allow_insights', value: false },
    db: { rpc: async (name, params) => { rpcCalls.push({ name, params }); return { data: { allow_insights: false }, error: null }; } },
  };
  const res = fakeRes();
  await app.routes['put /privacy/settings'](req, res);
  assert.equal(rpcCalls[0].name, 'privacy_set');
  assert.equal(rpcCalls[0].params.p_key, 'allow_insights');
  assert.equal(rpcCalls[0].params.p_value, false);
  assert.deepEqual(res.body, { allow_insights: false });
});

test('a role-refusal RPC error (P0001) is forwarded as a 400, not thrown', async () => {
  const app = register();
  const req = { tenantId: 't1', body: { key: 'allow_insights', value: false }, db: { rpc: async () => ({ data: null, error: { code: 'P0001', message: 'Only an owner or admin can change privacy settings' } }) } };
  const res = fakeRes();
  await app.routes['put /privacy/settings'](req, res);
  assert.equal(res.statusCode, 400);
  assert.deepEqual(res.body, { error: 'Only an owner or admin can change privacy settings' });
});
