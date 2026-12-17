// Route tests for dpias.js. No real database: schema(req).rpc is a stand-in, the same pattern
// sox-controls.test.js and encryption-keys.test.js already use.
const test = require('node:test');
const assert = require('node:assert/strict');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ACTIVITY_ID = '11111111-1111-1111-1111-111111111111';
const DPIA_ID = '22222222-2222-2222-2222-222222222222';
const USER_ID = '33333333-3333-3333-3333-333333333333';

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
  require('./dpias')(app, { sendError, UUID });
  const rpcCalls = [];
  const req = {
    tenantId: 't1', params: {}, body: {},
    db: { schema: (name) => ({ rpc: async (rpcName, params) => { rpcCalls.push({ schema: name, name: rpcName, params }); return rpcResult; } }) },
  };
  return { app, req, rpcCalls };
}

test('registers the processing, dpias and sign-off routes', () => {
  const { app } = register();
  assert.ok(app.routes['get /privacy/processing']);
  assert.ok(app.routes['post /privacy/dpias']);
  assert.ok(app.routes['put /privacy/dpias/:id']);
  assert.ok(app.routes['post /privacy/dpias/:id/sign-off']);
});

test('GET /privacy/processing calls grc.processing and returns its result as-is', async () => {
  const { app, req, rpcCalls } = register({ data: { activities: [], dpias: [], can_manage: true }, error: null });
  const res = fakeRes();
  await app.routes['get /privacy/processing'](req, res);
  assert.equal(rpcCalls[0].schema, 'grc');
  assert.equal(rpcCalls[0].name, 'processing');
  assert.deepEqual(res.body, { activities: [], dpias: [], can_manage: true });
});

test('POST /privacy/dpias rejects an invalid activity_id before touching the database', async () => {
  const { app, req, rpcCalls } = register();
  req.body = { activity_id: 'nope' };
  const res = fakeRes();
  await app.routes['post /privacy/dpias'](req, res);
  assert.equal(rpcCalls.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /privacy/dpias creates via grc.save_dpia with a 201', async () => {
  const { app, req, rpcCalls } = register({ data: DPIA_ID, error: null });
  req.body = { activity_id: ACTIVITY_ID, title: 'New HR analytics tool', necessity: 'Needed for payroll accuracy' };
  const res = fakeRes();
  await app.routes['post /privacy/dpias'](req, res);
  assert.equal(rpcCalls[0].name, 'save_dpia');
  assert.equal(rpcCalls[0].params.p_id, null);
  assert.equal(rpcCalls[0].params.p_data.activity_id, ACTIVITY_ID);
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, { id: DPIA_ID });
});

test('PUT /privacy/dpias/:id rejects a malformed id before touching the database', async () => {
  const { app, req, rpcCalls } = register();
  req.params = { id: 'nope' };
  req.body = { activity_id: ACTIVITY_ID };
  const res = fakeRes();
  await app.routes['put /privacy/dpias/:id'](req, res);
  assert.equal(rpcCalls.length, 0);
  assert.equal(res.statusCode, 400);
});

test('PUT /privacy/dpias/:id edits via grc.save_dpia with the given id', async () => {
  const { app, req, rpcCalls } = register({ data: DPIA_ID, error: null });
  req.params = { id: DPIA_ID };
  req.body = { activity_id: ACTIVITY_ID, necessity: 'Updated justification' };
  const res = fakeRes();
  await app.routes['put /privacy/dpias/:id'](req, res);
  assert.equal(rpcCalls[0].params.p_id, DPIA_ID);
  assert.deepEqual(res.body, { id: DPIA_ID });
});

test('POST /privacy/dpias/:id/sign-off rejects an invalid outcome before touching the database', async () => {
  const { app, req, rpcCalls } = register();
  req.params = { id: DPIA_ID };
  req.body = { outcome: 'maybe', signoff_by: USER_ID };
  const res = fakeRes();
  await app.routes['post /privacy/dpias/:id/sign-off'](req, res);
  assert.equal(rpcCalls.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /privacy/dpias/:id/sign-off calls grc.sign_off_dpia and returns the next review date', async () => {
  const { app, req, rpcCalls } = register({ data: '2027-12-01', error: null });
  req.params = { id: DPIA_ID };
  req.body = { outcome: 'proceed', signoff_by: USER_ID, outcome_note: 'Residual risk acceptable' };
  const res = fakeRes();
  await app.routes['post /privacy/dpias/:id/sign-off'](req, res);
  assert.equal(rpcCalls[0].name, 'sign_off_dpia');
  assert.equal(rpcCalls[0].params.p_id, DPIA_ID);
  assert.equal(rpcCalls[0].params.p_data.outcome, 'proceed');
  assert.deepEqual(res.body, { next_review_on: '2027-12-01' });
});

test('a P0001 RPC error whose message ends in "not found" is forwarded as a 404', async () => {
  const { app, req } = register({ data: null, error: { code: 'P0001', message: 'Not found' } });
  req.params = { id: DPIA_ID };
  req.body = { outcome: 'proceed', signoff_by: USER_ID };
  const res = fakeRes();
  await app.routes['post /privacy/dpias/:id/sign-off'](req, res);
  assert.equal(res.statusCode, 404);
});

test('a high-residual-risk refusal from grc.sign_off_dpia is forwarded as a 400, not thrown', async () => {
  const { app, req } = register({ data: null, error: { code: 'P0001', message: 'A high residual risk is left, so you must consult the regulator before you start (article 36). Reduce the risk or choose that outcome.' } });
  req.params = { id: DPIA_ID };
  req.body = { outcome: 'proceed', signoff_by: USER_ID };
  const res = fakeRes();
  await app.routes['post /privacy/dpias/:id/sign-off'](req, res);
  assert.equal(res.statusCode, 400);
  assert.match(res.body.error, /article 36/);
});
