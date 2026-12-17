// Route-load smoke test: a fake Express app records every route registered, with no real server or
// database. Confirms sox-controls.js wires up the control library, sample and test routes, plus the
// control-testing-automation overdue routes added in migration 6391, without throwing.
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

test('registerSoxControls registers the library, sample, test and overdue-automation routes', () => {
  const app = fakeApp();
  const registerSoxControls = require('./sox-controls');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  registerSoxControls(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /sox-controls'));
  assert.ok(paths.includes('post /sox-controls'));
  assert.ok(paths.includes('post /sox-controls/library'));
  assert.ok(paths.includes('get /sox-controls/:id/samples'));
  assert.ok(paths.includes('post /sox-controls/:id/samples'));
  assert.ok(paths.includes('get /sox-controls/:id/runs'));
  assert.ok(paths.includes('post /sox-controls/:id/test'));
  assert.ok(paths.includes('get /sox-controls/overdue'));
  assert.ok(paths.includes('post /sox-controls/overdue/alerts/run'));
});

test('GET /sox-controls/overdue calls compliance.sox_control_overdue and ranks the result', async () => {
  const routes = {};
  const app = {
    get: (path, fn) => { routes[`get ${path}`] = fn; },
    post: (path, fn) => { routes[`post ${path}`] = fn; },
  };
  const registerSoxControls = require('./sox-controls');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  registerSoxControls(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const rpcCalls = [];
  const req = {
    tenantId: 'tenant-1',
    db: {
      schema: () => ({
        rpc: async (name, params) => {
          rpcCalls.push({ name, params });
          return { data: [{ code: 'B', next_due: '2026-12-01' }, { code: 'A', next_due: '2026-12-10' }], error: null };
        },
      }),
    },
  };
  let jsonBody = null;
  const res = { json: (body) => { jsonBody = body; } };
  await routes['get /sox-controls/overdue'](req, res);

  assert.equal(rpcCalls.length, 1);
  assert.equal(rpcCalls[0].name, 'sox_control_overdue');
  assert.equal(rpcCalls[0].params.p_tenant, 'tenant-1');
  assert.ok(Array.isArray(jsonBody));
  assert.deepEqual(jsonBody.map((row) => row.code), ['B', 'A']);
});

test('POST /sox-controls/overdue/alerts/run calls compliance.sox_control_alerts_run and returns its summary', async () => {
  const routes = {};
  const app = {
    get: (path, fn) => { routes[`get ${path}`] = fn; },
    post: (path, fn) => { routes[`post ${path}`] = fn; },
  };
  const registerSoxControls = require('./sox-controls');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  registerSoxControls(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const req = {
    tenantId: 'tenant-1',
    db: { schema: () => ({ rpc: async () => ({ data: { checked_tenant: 'tenant-1', overdue_notified: 2 }, error: null }) }) },
  };
  let jsonBody = null;
  const res = { json: (body) => { jsonBody = body; } };
  await routes['post /sox-controls/overdue/alerts/run'](req, res);

  assert.deepEqual(jsonBody, { checked_tenant: 'tenant-1', overdue_notified: 2 });
});

test('POST /sox-controls/overdue/alerts/run maps an RPC role refusal (P0001) to a 400', async () => {
  const routes = {};
  const app = {
    get: (path, fn) => { routes[`get ${path}`] = fn; },
    post: (path, fn) => { routes[`post ${path}`] = fn; },
  };
  const registerSoxControls = require('./sox-controls');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  let sentError = null;
  registerSoxControls(app, { sendError: (res, error) => { sentError = error; }, UUID });

  const req = {
    tenantId: 'tenant-1',
    db: {
      schema: () => ({
        rpc: async () => ({ data: null, error: { code: 'P0001', message: 'Only an owner, admin or accountant can run the SOX control overdue check' } }),
      }),
    },
  };
  const res = { json: () => {} };
  await routes['post /sox-controls/overdue/alerts/run'](req, res);

  assert.ok(sentError);
  assert.equal(sentError.status, 400);
  assert.match(sentError.message, /owner, admin or accountant/);
});
