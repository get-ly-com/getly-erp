// Route tests for the data-sync quality-check endpoints (gap register category 52, "Data quality
// checks"). No real database: RPC calls are recorded and stubbed, same pattern sox-controls.test.js
// uses for compliance's RPC-backed routes.
const test = require('node:test');
const assert = require('node:assert/strict');

function fakeApp() {
  const routes = {};
  const app = {};
  ['get', 'post', 'delete'].forEach((method) => {
    app[method] = (path, fn) => { routes[`${method} ${path}`] = fn; };
  });
  app.routes = routes;
  return app;
}

function fakeRes() {
  const res = { statusCode: 200, body: undefined, ended: false };
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => { res.body = body; return res; };
  res.end = () => { res.ended = true; return res; };
  return res;
}

function register(rpcImpl) {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  const registerSyncQuality = require('./sync-quality');
  registerSyncQuality(app, { sendError });
  const rpcCalls = [];
  const req = {
    tenantId: 'tenant-1',
    query: {},
    params: {},
    body: {},
    db: { schema: () => ({ rpc: async (name, params) => { rpcCalls.push({ name, params }); return rpcImpl(name, params); } }) },
  };
  return { app, req, rpcCalls };
}

test('registers the quality summary, rule-save and rule-delete routes', () => {
  const { app } = register(async () => ({ data: {}, error: null }));
  assert.ok(app.routes['get /sync/quality']);
  assert.ok(app.routes['post /sync/quality/rules']);
  assert.ok(app.routes['delete /sync/quality/rules/:id']);
});

test('GET /sync/quality calls sync_quality_summary with the tenant and no job filter by default', async () => {
  const { app, req, rpcCalls } = register(async () => ({ data: { rules: [], recent_issues: [] }, error: null }));
  const res = fakeRes();
  await app.routes['get /sync/quality'](req, res);
  assert.equal(res.statusCode, 200);
  assert.deepEqual(res.body, { rules: [], recent_issues: [] });
  assert.equal(rpcCalls[0].name, 'sync_quality_summary');
  assert.equal(rpcCalls[0].params.p_tenant, 'tenant-1');
  assert.equal(rpcCalls[0].params.p_job, null);
});

test('GET /sync/quality rejects a malformed job_id before calling the database', async () => {
  const { app, req, rpcCalls } = register(async () => ({ data: {}, error: null }));
  req.query.job_id = 'not-a-uuid';
  const res = fakeRes();
  await app.routes['get /sync/quality'](req, res);
  assert.equal(res.statusCode, 400);
  assert.equal(rpcCalls.length, 0);
});

test('POST /sync/quality/rules validates input before calling sync_quality_rule_save', async () => {
  const { app, req, rpcCalls } = register(async () => ({ data: {}, error: null }));
  req.body = { job_id: '11111111-1111-1111-1111-111111111111', field: 'email', rule_type: 'bogus' };
  const res = fakeRes();
  await app.routes['post /sync/quality/rules'](req, res);
  assert.equal(res.statusCode, 400);
  assert.equal(rpcCalls.length, 0);
});

test('POST /sync/quality/rules saves a valid required rule', async () => {
  const jobId = '11111111-1111-1111-1111-111111111111';
  const { app, req, rpcCalls } = register(async () => ({ data: { id: 'r1', field: 'email', rule_type: 'required' }, error: null }));
  req.body = { job_id: jobId, field: 'email', rule_type: 'required' };
  const res = fakeRes();
  await app.routes['post /sync/quality/rules'](req, res);
  assert.equal(res.statusCode, 201);
  assert.equal(res.body.id, 'r1');
  assert.equal(rpcCalls[0].name, 'sync_quality_rule_save');
  assert.equal(rpcCalls[0].params.p_job, jobId);
  assert.equal(rpcCalls[0].params.p_field, 'email');
  assert.equal(rpcCalls[0].params.p_active, true);
});

test('DELETE /sync/quality/rules/:id rejects a malformed id before calling the database', async () => {
  const { app, req, rpcCalls } = register(async () => ({ data: null, error: null }));
  req.params.id = 'nope';
  const res = fakeRes();
  await app.routes['delete /sync/quality/rules/:id'](req, res);
  assert.equal(res.statusCode, 400);
  assert.equal(rpcCalls.length, 0);
});

test('DELETE /sync/quality/rules/:id calls sync_quality_rule_delete and returns 204', async () => {
  const ruleId = '22222222-2222-2222-2222-222222222222';
  const { app, req, rpcCalls } = register(async () => ({ data: null, error: null }));
  req.params.id = ruleId;
  const res = fakeRes();
  await app.routes['delete /sync/quality/rules/:id'](req, res);
  assert.equal(res.statusCode, 204);
  assert.equal(res.ended, true);
  assert.equal(rpcCalls[0].name, 'sync_quality_rule_delete');
  assert.equal(rpcCalls[0].params.p_rule, ruleId);
});

test('a membership refusal from sync_quality_summary (P0001 "Not found") becomes a 404', async () => {
  const { app, req } = register(async () => ({ data: null, error: { code: 'P0001', message: 'Not found' } }));
  const res = fakeRes();
  await app.routes['get /sync/quality'](req, res);
  assert.equal(res.statusCode, 404);
});

test('an owner/admin-only refusal from sync_quality_rule_save becomes a 403', async () => {
  const jobId = '11111111-1111-1111-1111-111111111111';
  const { app, req } = register(async () => ({ data: null, error: { code: 'P0001', message: 'Only the owner and admins can manage data sync' } }));
  req.body = { job_id: jobId, field: 'email', rule_type: 'required' };
  const res = fakeRes();
  await app.routes['post /sync/quality/rules'](req, res);
  assert.equal(res.statusCode, 403);
});
