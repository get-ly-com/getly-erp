// Route-load smoke test plus handler behaviour against a fake Supabase-style RPC client,
// same convention as hr-service/diversity.test.js and accounting-service/sox-dashboard.test.js:
// no real server or database, just confirm sign.js wires up its routes and forwards to the
// right RPC with the right shape.
const test = require('node:test');
const assert = require('node:assert/strict');

function fakeApp() {
  const routes = [];
  const app = {};
  ['get', 'post', 'put', 'delete'].forEach((method) => {
    app[method] = (path, handler) => routes.push({ method, path, handler });
  });
  app.routes = routes;
  return app;
}

function fakeDb({ data, error } = {}) {
  const calls = [];
  const db = {
    schema: () => ({
      rpc: async (name, params) => {
        calls.push({ name, params });
        return { data: data ?? null, error: error ?? null };
      }
    })
  };
  return { db, calls };
}

const UUID_A = '11111111-1111-1111-1111-111111111111';
const UUID_B = '22222222-2222-2222-2222-222222222222';

function registerFresh() {
  delete require.cache[require.resolve('./sign')];
  return require('./sign');
}

test('register wires up every sign-requests route', () => {
  const app = fakeApp();
  registerFresh()(app, { sendError: () => {} });
  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('post /sign-requests'));
  assert.ok(paths.includes('get /sign-requests'));
  assert.ok(paths.includes('get /sign-requests/:requestId'));
  assert.ok(paths.includes('post /sign-requests/:requestId/send'));
  assert.ok(paths.includes('post /sign-requests/:requestId/cancel'));
  assert.ok(paths.includes('post /sign-requests/:requestId/signers/:signerId/remind'));
  assert.ok(paths.includes('post /sign-requests/:requestId/signers/:signerId/record'));
  assert.ok(paths.includes('put /sign-requests/:requestId/signers/:position/verification'));
  assert.ok(paths.includes('get /sign-requests/:requestId/verification'));
  assert.ok(paths.includes('post /sign-requests/:requestId/save-as-template'));
  assert.ok(paths.includes('delete /sign-templates/:templateId'));
});

test('POST /sign-requests forwards a validated ad-hoc request to docs.sign_create', async () => {
  const app = fakeApp();
  registerFresh()(app, { sendError: (res, error) => { throw error; } });
  const { db, calls } = fakeDb({ data: UUID_A });

  const req = { tenantId: 't1', db, body: { document_id: UUID_B, signers: [{ name: 'Alex' }] } };
  let body, status;
  const res = { status: (s) => { status = s; return res; }, json: (b) => { body = b; } };

  const handler = app.routes.find((r) => r.method === 'post' && r.path === '/sign-requests').handler;
  await handler(req, res);

  assert.equal(status, 201);
  assert.deepEqual(body, { id: UUID_A });
  assert.equal(calls[0].name, 'sign_create');
  assert.equal(calls[0].params.p_tenant, 't1');
  assert.equal(calls[0].params.p_data.document_id, UUID_B);
  assert.equal(calls[0].params.p_data.signers[0].name, 'Alex');
});

test('POST /sign-requests rejects a body with neither template nor document as a 400, never reaching the database', async () => {
  const app = fakeApp();
  let sentError = null;
  registerFresh()(app, { sendError: (res, error) => { sentError = error; } });
  const { db, calls } = fakeDb();

  const req = { tenantId: 't1', db, body: {} };
  const res = { status: () => res, json: () => {} };
  const handler = app.routes.find((r) => r.method === 'post' && r.path === '/sign-requests').handler;
  await handler(req, res);

  assert.equal(sentError.status, 400);
  assert.equal(calls.length, 0);
});

test('GET /sign-requests/:requestId rejects a malformed id as 404 without calling the database', async () => {
  const app = fakeApp();
  let sentError = null;
  registerFresh()(app, { sendError: (res, error) => { sentError = error; } });
  const { db, calls } = fakeDb();

  const req = { tenantId: 't1', db, params: { requestId: 'not-a-uuid' } };
  const res = { json: () => {} };
  const handler = app.routes.find((r) => r.method === 'get' && r.path === '/sign-requests/:requestId').handler;
  await handler(req, res);

  assert.equal(sentError.status, 404);
  assert.equal(calls.length, 0);
});

test('POST .../record forwards the reference and hash to docs.sign_record_signature', async () => {
  const app = fakeApp();
  registerFresh()(app, { sendError: (res, error) => { throw error; } });
  const hash = 'a'.repeat(64);
  const { db, calls } = fakeDb({ data: { completed: false, signer_id: UUID_B, request_id: UUID_A } });

  const req = {
    tenantId: 't1',
    db,
    params: { requestId: UUID_A, signerId: UUID_B },
    body: { reference: 'Scanned wet-ink copy', hash }
  };
  let status, body;
  const res = { status: (s) => { status = s; return res; }, json: (b) => { body = b; } };

  const handler = app.routes.find(
    (r) => r.method === 'post' && r.path === '/sign-requests/:requestId/signers/:signerId/record'
  ).handler;
  await handler(req, res);

  assert.equal(status, 201);
  assert.equal(body.completed, false);
  assert.equal(calls[0].name, 'sign_record_signature');
  assert.equal(calls[0].params.p_request, UUID_A);
  assert.equal(calls[0].params.p_signer, UUID_B);
  assert.equal(calls[0].params.p_reference, 'Scanned wet-ink copy');
  assert.equal(calls[0].params.p_hash, hash);
});

test('POST .../record rejects a missing reference as 400 without calling the database', async () => {
  const app = fakeApp();
  let sentError = null;
  registerFresh()(app, { sendError: (res, error) => { sentError = error; } });
  const { db, calls } = fakeDb();

  const req = { tenantId: 't1', db, params: { requestId: UUID_A, signerId: UUID_B }, body: {} };
  const res = { status: () => res, json: () => {} };
  const handler = app.routes.find(
    (r) => r.method === 'post' && r.path === '/sign-requests/:requestId/signers/:signerId/record'
  ).handler;
  await handler(req, res);

  assert.equal(sentError.status, 400);
  assert.equal(calls.length, 0);
});

test('PUT .../verification forwards position and method to docs.sign_set_verification', async () => {
  const app = fakeApp();
  registerFresh()(app, { sendError: (res, error) => { throw error; } });
  const { db, calls } = fakeDb();

  const req = { tenantId: 't1', db, params: { requestId: UUID_A, position: '2' }, body: { method: 'email' } };
  const res = { json: () => {} };
  const handler = app.routes.find(
    (r) => r.method === 'put' && r.path === '/sign-requests/:requestId/signers/:position/verification'
  ).handler;
  await handler(req, res);

  assert.equal(calls[0].name, 'sign_set_verification');
  assert.equal(calls[0].params.p_position, 2);
  assert.equal(calls[0].params.p_method, 'email');
});

test('POST .../cancel sends an undefined reason as null, not the string "undefined"', async () => {
  const app = fakeApp();
  registerFresh()(app, { sendError: (res, error) => { throw error; } });
  const { db, calls } = fakeDb();

  const req = { tenantId: 't1', db, params: { requestId: UUID_A }, body: {} };
  const res = { json: () => {} };
  const handler = app.routes.find((r) => r.method === 'post' && r.path === '/sign-requests/:requestId/cancel').handler;
  await handler(req, res);

  assert.equal(calls[0].name, 'sign_cancel');
  assert.equal(calls[0].params.p_reason, null);
});
