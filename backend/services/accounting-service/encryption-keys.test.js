// Route-load smoke test, mirrored from sox-controls.test.js: a fake Express app records every
// route registered, with no real server or database.
const test = require('node:test');
const assert = require('node:assert/strict');

function fakeApp() {
  const routes = [];
  const app = {};
  ['get', 'post', 'put', 'delete', 'patch'].forEach((method) => {
    app[method] = (path) => routes.push({ method, path });
  });
  app.routes = routes;
  return app;
}

test('registerEncryptionKeys registers the rotation-overdue routes', () => {
  const app = fakeApp();
  const registerEncryptionKeys = require('./encryption-keys');
  registerEncryptionKeys(app, { sendError: () => {} });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /encryption-keys/rotation-overdue'));
  assert.ok(paths.includes('post /encryption-keys/rotation-overdue/alerts/run'));
});

test('GET /encryption-keys/rotation-overdue calls security.enc_key_overdue and ranks the result', async () => {
  const routes = {};
  const app = {
    get: (path, fn) => { routes[`get ${path}`] = fn; },
    post: (path, fn) => { routes[`post ${path}`] = fn; },
  };
  const registerEncryptionKeys = require('./encryption-keys');
  registerEncryptionKeys(app, { sendError: (res, error) => { res.sentError = error; } });

  const rpcCalls = [];
  const req = {
    tenantId: 'tenant-1',
    db: {
      schema: (name) => ({
        rpc: async (rpcName, params) => {
          rpcCalls.push({ schema: name, name: rpcName, params });
          return { data: [{ name: 'b-key', next_due: '2026-12-01' }, { name: 'a-key', next_due: '2026-12-10' }], error: null };
        },
      }),
    },
  };
  let jsonBody = null;
  const res = { json: (body) => { jsonBody = body; } };
  await routes['get /encryption-keys/rotation-overdue'](req, res);

  assert.equal(rpcCalls.length, 1);
  assert.equal(rpcCalls[0].schema, 'security');
  assert.equal(rpcCalls[0].name, 'enc_key_overdue');
  assert.equal(rpcCalls[0].params.p_tenant, 'tenant-1');
  assert.ok(Array.isArray(jsonBody));
  assert.deepEqual(jsonBody.map((row) => row.name), ['b-key', 'a-key']);
});

test('POST /encryption-keys/rotation-overdue/alerts/run calls enc_key_rotation_alerts_run and returns its summary', async () => {
  const routes = {};
  const app = {
    get: (path, fn) => { routes[`get ${path}`] = fn; },
    post: (path, fn) => { routes[`post ${path}`] = fn; },
  };
  const registerEncryptionKeys = require('./encryption-keys');
  registerEncryptionKeys(app, { sendError: (res, error) => { res.sentError = error; } });

  const req = {
    tenantId: 'tenant-1',
    db: { schema: () => ({ rpc: async () => ({ data: { checked_tenant: 'tenant-1', overdue_notified: 3 }, error: null }) }) },
  };
  let jsonBody = null;
  const res = { json: (body) => { jsonBody = body; } };
  await routes['post /encryption-keys/rotation-overdue/alerts/run'](req, res);

  assert.deepEqual(jsonBody, { checked_tenant: 'tenant-1', overdue_notified: 3 });
});

test('GET /encryption-keys/rotation-overdue maps an RPC role refusal (42501) to a 403', async () => {
  const routes = {};
  const app = {
    get: (path, fn) => { routes[`get ${path}`] = fn; },
    post: (path, fn) => { routes[`post ${path}`] = fn; },
  };
  const registerEncryptionKeys = require('./encryption-keys');
  let sentError = null;
  registerEncryptionKeys(app, { sendError: (res, error) => { sentError = error; } });

  const req = {
    tenantId: 'tenant-1',
    db: { schema: () => ({ rpc: async () => ({ data: null, error: { code: '42501', message: 'Only owner, admin can do that' } }) }) },
  };
  const res = { json: () => {} };
  await routes['get /encryption-keys/rotation-overdue'](req, res);

  assert.equal(sentError.status, 403);
  assert.equal(sentError.message, 'Only owner, admin can do that');
});
