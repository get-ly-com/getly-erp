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

function fakeReq({ rpcResult = { data: null, error: null } } = {}) {
  const calls = { rpc: [] };
  const req = {
    tenantId: 't1',
    db: {
      schema(name) {
        assert.equal(name, 'accounting');
        return {
          rpc(fn, params) {
            calls.rpc.push({ fn, params });
            return Promise.resolve(rpcResult);
          },
        };
      },
    },
  };
  return { req, calls };
}

function register(options) {
  const app = fakeApp();
  const sendError = (res, error) => res.status(error.status || 400).json({ error: error.message });
  require('./sod-access')(app, { sendError });
  const { req, calls } = fakeReq(options);
  return { app, req, calls, sendError };
}

test('GET /sod/overview calls accounting.sod_overview with the tenant and returns it as-is', async () => {
  const overview = { can_manage: true, duties: [], rules: [], conflicts: [], violations: [] };
  const { app, req, calls } = register({ rpcResult: { data: overview, error: null } });
  const res = fakeRes();
  await app.routes.get['/sod/overview'](req, res);
  assert.equal(calls.rpc[0].fn, 'sod_overview');
  assert.equal(calls.rpc[0].params.p_tenant, 't1');
  assert.deepEqual(res.body, overview);
});

test('GET /sod/overview returns an empty object when the RPC returns nothing', async () => {
  const { app, req } = register({ rpcResult: { data: null, error: null } });
  const res = fakeRes();
  await app.routes.get['/sod/overview'](req, res);
  assert.deepEqual(res.body, {});
});

test('GET /sod/overview forwards a database error through sendError, not throws', async () => {
  const { app, req } = register({ rpcResult: { data: null, error: { message: 'boom' } } });
  const res = fakeRes();
  await app.routes.get['/sod/overview'](req, res);
  assert.equal(res.statusCode, 400);
  assert.deepEqual(res.body, { error: 'boom' });
});

test('GET /sod/conflicts re-ranks the overview by worst severity', async () => {
  const overview = {
    can_manage: false,
    duties: [{ code: 'create_vendor' }],
    rules: [{ code: 'r1' }],
    conflicts: [
      { user_id: 'u-low', email: 'low@x.com', role: 'accountant', rule_code: 'r1', severity: 'medium' },
      { user_id: 'u-high', email: 'high@x.com', role: 'owner', rule_code: 'r2', severity: 'critical' },
    ],
    violations: [],
  };
  const { app, req, calls } = register({ rpcResult: { data: overview, error: null } });
  const res = fakeRes();
  await app.routes.get['/sod/conflicts'](req, res);
  assert.equal(calls.rpc[0].fn, 'sod_overview');
  assert.equal(res.body.conflict_count, 2);
  assert.equal(res.body.members_with_flags[0].user_id, 'u-high');
  assert.equal(res.body.members_with_flags[0].worst_severity, 'critical');
});

test('GET /sod/conflicts forwards a database error through sendError, not throws', async () => {
  const { app, req } = register({ rpcResult: { data: null, error: { message: 'boom' } } });
  const res = fakeRes();
  await app.routes.get['/sod/conflicts'](req, res);
  assert.equal(res.statusCode, 400);
  assert.deepEqual(res.body, { error: 'boom' });
});
