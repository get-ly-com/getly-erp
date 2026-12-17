// Route tests for privacy-requests.js. No real database: schema(req).rpc is a stand-in, the same
// pattern sox-controls.test.js and encryption-keys.test.js already use.
const test = require('node:test');
const assert = require('node:assert/strict');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const REQUEST_ID = '11111111-1111-1111-1111-111111111111';

function fakeApp() {
  const routes = {};
  return {
    get: (path, fn) => { routes[`get ${path}`] = fn; },
    post: (path, fn) => { routes[`post ${path}`] = fn; },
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
function register(rpcResult = { data: null, error: null }) {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./privacy-requests')(app, { sendError, UUID });
  const rpcCalls = [];
  const req = {
    tenantId: 't1', params: {}, body: {},
    db: { schema: (name) => ({ rpc: async (rpcName, params) => { rpcCalls.push({ schema: name, name: rpcName, params }); return rpcResult; } }) },
  };
  return { app, req, rpcCalls };
}

test('registers every privacy-request route', () => {
  const { app } = register();
  assert.ok(app.routes['get /privacy/requests']);
  assert.ok(app.routes['get /privacy/requests/overdue']);
  assert.ok(app.routes['post /privacy/requests']);
  assert.ok(app.routes['put /privacy/requests/:id']);
  assert.ok(app.routes['post /privacy/requests/:id/status']);
  assert.ok(app.routes['post /privacy/requests/overdue/alerts/run']);
});

test('GET /privacy/requests calls grc.privacy_request_list for this tenant', async () => {
  const { app, req, rpcCalls } = register({ data: [{ id: REQUEST_ID, ref: 1 }], error: null });
  const res = fakeRes();
  await app.routes['get /privacy/requests'](req, res);
  assert.equal(rpcCalls[0].schema, 'grc');
  assert.equal(rpcCalls[0].name, 'privacy_request_list');
  assert.equal(rpcCalls[0].params.p_tenant, 't1');
  assert.deepEqual(res.body, [{ id: REQUEST_ID, ref: 1 }]);
});

test('GET /privacy/requests/overdue calls grc.privacy_request_overdue', async () => {
  const { app, req, rpcCalls } = register({ data: [{ id: REQUEST_ID }], error: null });
  const res = fakeRes();
  await app.routes['get /privacy/requests/overdue'](req, res);
  assert.equal(rpcCalls[0].name, 'privacy_request_overdue');
  assert.deepEqual(res.body, [{ id: REQUEST_ID }]);
});

test('POST /privacy/requests rejects a missing subject name before touching the database', async () => {
  const { app, req, rpcCalls } = register();
  req.body = { kind: 'access' };
  const res = fakeRes();
  await app.routes['post /privacy/requests'](req, res);
  assert.equal(rpcCalls.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /privacy/requests logs a request via grc.save_privacy_request with a 201', async () => {
  const { app, req, rpcCalls } = register({ data: REQUEST_ID, error: null });
  req.body = { kind: 'delete', subject_name: 'Jane Doe', subject_email: 'jane@example.com', received_on: '2026-12-10' };
  const res = fakeRes();
  await app.routes['post /privacy/requests'](req, res);
  assert.equal(rpcCalls[0].name, 'save_privacy_request');
  assert.equal(rpcCalls[0].params.p_id, null);
  assert.equal(rpcCalls[0].params.p_data.subject_name, 'Jane Doe');
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, { id: REQUEST_ID });
});

test('PUT /privacy/requests/:id rejects a malformed id before touching the database', async () => {
  const { app, req, rpcCalls } = register();
  req.params = { id: 'nope' };
  req.body = { subject_name: 'Jane Doe' };
  const res = fakeRes();
  await app.routes['put /privacy/requests/:id'](req, res);
  assert.equal(rpcCalls.length, 0);
  assert.equal(res.statusCode, 400);
});

test('PUT /privacy/requests/:id edits via grc.save_privacy_request with the given id', async () => {
  const { app, req, rpcCalls } = register({ data: REQUEST_ID, error: null });
  req.params = { id: REQUEST_ID };
  req.body = { subject_name: 'Jane A. Doe' };
  const res = fakeRes();
  await app.routes['put /privacy/requests/:id'](req, res);
  assert.equal(rpcCalls[0].params.p_id, REQUEST_ID);
  assert.deepEqual(res.body, { id: REQUEST_ID });
});

test('POST /privacy/requests/:id/status rejects an unknown status before touching the database', async () => {
  const { app, req, rpcCalls } = register();
  req.params = { id: REQUEST_ID };
  req.body = { status: 'archived' };
  const res = fakeRes();
  await app.routes['post /privacy/requests/:id/status'](req, res);
  assert.equal(rpcCalls.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /privacy/requests/:id/status calls grc.set_privacy_request_status with the status and findings', async () => {
  const { app, req, rpcCalls } = register({ data: REQUEST_ID, error: null });
  req.params = { id: REQUEST_ID };
  req.body = { status: 'completed', findings: { exported: true } };
  const res = fakeRes();
  await app.routes['post /privacy/requests/:id/status'](req, res);
  assert.equal(rpcCalls[0].name, 'set_privacy_request_status');
  assert.equal(rpcCalls[0].params.p_status, 'completed');
  assert.deepEqual(rpcCalls[0].params.p_findings, { exported: true });
  assert.deepEqual(res.body, { id: REQUEST_ID });
});

test('POST /privacy/requests/overdue/alerts/run calls grc.privacy_request_alerts_run and returns its summary', async () => {
  const { app, req, rpcCalls } = register({ data: { checked_tenant: 't1', overdue_notified: 2 }, error: null });
  const res = fakeRes();
  await app.routes['post /privacy/requests/overdue/alerts/run'](req, res);
  assert.equal(rpcCalls[0].name, 'privacy_request_alerts_run');
  assert.deepEqual(res.body, { checked_tenant: 't1', overdue_notified: 2 });
});

test('a role-refusal RPC error (P0001, not "not found") is forwarded as a 400', async () => {
  const { app, req } = register({ data: null, error: { code: 'P0001', message: 'Only owners and admins can do that' } });
  const res = fakeRes();
  await app.routes['get /privacy/requests'](req, res);
  assert.equal(res.statusCode, 400);
  assert.deepEqual(res.body, { error: 'Only owners and admins can do that' });
});

test('a "not found" RPC error (P0001) is forwarded as a 404', async () => {
  const { app, req } = register({ data: null, error: { code: 'P0001', message: 'Not found' } });
  req.params = { id: REQUEST_ID };
  req.body = { subject_name: 'Jane Doe' };
  const res = fakeRes();
  await app.routes['put /privacy/requests/:id'](req, res);
  assert.equal(res.statusCode, 404);
});
