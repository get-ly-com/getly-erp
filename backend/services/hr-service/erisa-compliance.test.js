// Route-load and RPC-wiring smoke tests, same style as accounting-service/sox-controls.test.js: a
// fake Express app / fake req.db records calls, with no real server or database.
const test = require('node:test');
const assert = require('node:assert/strict');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const SOURCE_ID = '11111111-1111-1111-1111-111111111111';

function fakeApp() {
  const routes = [];
  const app = {};
  ['get', 'post', 'put', 'delete', 'patch'].forEach((method) => {
    app[method] = (path) => routes.push({ method, path });
  });
  app.routes = routes;
  return app;
}

function routedApp() {
  const routes = {};
  const app = {
    get: (path, fn) => { routes[`get ${path}`] = fn; },
    post: (path, fn) => { routes[`post ${path}`] = fn; },
  };
  return { app, routes };
}

test('registerErisaCompliance registers the overdue, alerts and mark-sent routes', () => {
  const app = fakeApp();
  const registerErisaCompliance = require('./erisa-compliance');
  registerErisaCompliance(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /benefits/erisa-compliance/overdue'));
  assert.ok(paths.includes('post /benefits/erisa-compliance/overdue/alerts/run'));
  assert.ok(paths.includes('post /benefits/erisa-compliance/notices/mark-sent'));
});

test('GET /benefits/erisa-compliance/overdue calls compliance.erisa_notices_overdue and ranks the result', async () => {
  const { app, routes } = routedApp();
  const registerErisaCompliance = require('./erisa-compliance');
  const rpcCalls = [];
  registerErisaCompliance(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const req = {
    tenantId: 'tenant-1',
    db: {
      schema: () => ({
        rpc: async (name, params) => {
          rpcCalls.push({ name, params });
          return {
            data: [
              { notice_type: 'spd', employee_id: 'e1', employee_name: 'Amy', source_id: SOURCE_ID, trigger_date: '2026-09-01', due_date: '2026-11-30' },
              { notice_type: 'cobra', employee_id: 'e2', employee_name: 'Zed', source_id: SOURCE_ID, trigger_date: '2026-12-01', due_date: '2026-12-15' },
            ],
            error: null,
          };
        },
      }),
    },
  };
  let jsonBody = null;
  const res = { json: (body) => { jsonBody = body; } };
  await routes['get /benefits/erisa-compliance/overdue'](req, res);

  assert.equal(rpcCalls.length, 1);
  assert.equal(rpcCalls[0].name, 'erisa_notices_overdue');
  assert.equal(rpcCalls[0].params.p_tenant, 'tenant-1');
  assert.ok(Array.isArray(jsonBody));
  // 2026-11-30 is further in the past than 2026-12-15 as of today, so SPD leads.
  assert.deepEqual(jsonBody.map((row) => row.employee_name), ['Amy', 'Zed']);
});

test('POST /benefits/erisa-compliance/overdue/alerts/run calls compliance.erisa_alerts_run and returns its summary', async () => {
  const { app, routes } = routedApp();
  const registerErisaCompliance = require('./erisa-compliance');
  registerErisaCompliance(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const req = {
    tenantId: 'tenant-1',
    db: { schema: () => ({ rpc: async () => ({ data: { checked_tenant: 'tenant-1', overdue_notified: 2 }, error: null }) }) },
  };
  let jsonBody = null;
  const res = { json: (body) => { jsonBody = body; } };
  await routes['post /benefits/erisa-compliance/overdue/alerts/run'](req, res);

  assert.deepEqual(jsonBody, { checked_tenant: 'tenant-1', overdue_notified: 2 });
});

test('POST /benefits/erisa-compliance/overdue/alerts/run maps an RPC role refusal (P0001) to a 400', async () => {
  const { app, routes } = routedApp();
  const registerErisaCompliance = require('./erisa-compliance');
  let sentError = null;
  registerErisaCompliance(app, { sendError: (res, error) => { sentError = error; }, UUID });

  const req = {
    tenantId: 'tenant-1',
    db: {
      schema: () => ({
        rpc: async () => ({ data: null, error: { code: 'P0001', message: 'Only an owner or admin can run the ERISA notice overdue check' } }),
      }),
    },
  };
  const res = { json: () => {} };
  await routes['post /benefits/erisa-compliance/overdue/alerts/run'](req, res);

  assert.ok(sentError);
  assert.equal(sentError.status, 400);
  assert.match(sentError.message, /owner or admin/);
});

test('POST /benefits/erisa-compliance/notices/mark-sent rejects an unknown notice_type before calling the database', async () => {
  const { app, routes } = routedApp();
  const registerErisaCompliance = require('./erisa-compliance');
  let sentError = null;
  let rpcCalled = false;
  registerErisaCompliance(app, { sendError: (res, error) => { sentError = error; }, UUID });

  const req = {
    tenantId: 'tenant-1',
    body: { notice_type: 'form5500', source_id: SOURCE_ID },
    db: { schema: () => ({ rpc: async () => { rpcCalled = true; return { data: null, error: null }; } }) },
  };
  const res = { json: () => {} };
  await routes['post /benefits/erisa-compliance/notices/mark-sent'](req, res);

  assert.ok(sentError);
  assert.equal(sentError.status, 400);
  assert.equal(rpcCalled, false);
});

test('POST /benefits/erisa-compliance/notices/mark-sent rejects a non-UUID source_id', async () => {
  const { app, routes } = routedApp();
  const registerErisaCompliance = require('./erisa-compliance');
  let sentError = null;
  registerErisaCompliance(app, { sendError: (res, error) => { sentError = error; }, UUID });

  const req = {
    tenantId: 'tenant-1',
    body: { notice_type: 'spd', source_id: 'not-a-uuid' },
    db: { schema: () => ({ rpc: async () => ({ data: null, error: null }) }) },
  };
  const res = { json: () => {} };
  await routes['post /benefits/erisa-compliance/notices/mark-sent'](req, res);

  assert.ok(sentError);
  assert.equal(sentError.status, 400);
});

test('POST /benefits/erisa-compliance/notices/mark-sent calls compliance.erisa_notice_mark_sent with the right params', async () => {
  const { app, routes } = routedApp();
  const registerErisaCompliance = require('./erisa-compliance');
  const rpcCalls = [];
  registerErisaCompliance(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const req = {
    tenantId: 'tenant-1',
    body: { notice_type: 'cobra', source_id: SOURCE_ID },
    db: {
      schema: () => ({
        rpc: async (name, params) => {
          rpcCalls.push({ name, params });
          return { data: { id: SOURCE_ID, tenant_id: 'tenant-1', notice_type: 'cobra', source_id: SOURCE_ID }, error: null };
        },
      }),
    },
  };
  let status = null;
  let jsonBody = null;
  const res = { status: (code) => { status = code; return res; }, json: (body) => { jsonBody = body; } };
  await routes['post /benefits/erisa-compliance/notices/mark-sent'](req, res);

  assert.equal(rpcCalls.length, 1);
  assert.equal(rpcCalls[0].name, 'erisa_notice_mark_sent');
  assert.equal(rpcCalls[0].params.p_tenant, 'tenant-1');
  assert.equal(rpcCalls[0].params.p_notice_type, 'cobra');
  assert.equal(rpcCalls[0].params.p_source_id, SOURCE_ID);
  assert.equal(status, 201);
  assert.equal(jsonBody.notice_type, 'cobra');
});
