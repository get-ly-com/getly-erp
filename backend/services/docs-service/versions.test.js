// Route-load smoke test plus handler behaviour against a fake Supabase-style RPC client,
// same convention as sign.test.js.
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
  delete require.cache[require.resolve('./versions')];
  return require('./versions');
}

test('register wires up every versions route', () => {
  const app = fakeApp();
  registerFresh()(app, { sendError: () => {} });
  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('post /uploads'));
  assert.ok(paths.includes('post /uploads/:uploadId/finish'));
  assert.ok(paths.includes('get /documents/:documentId/versions'));
  assert.ok(paths.includes('get /documents/:documentId/version-approvals'));
  assert.ok(paths.includes('post /documents/:documentId/version-approvals'));
  assert.ok(paths.includes('post /documents/:documentId/version-approvals/decide'));
  assert.ok(paths.includes('delete /documents/:documentId/version-approvals'));
});

test('POST /uploads forwards name and size to docs.upload_start', async () => {
  const app = fakeApp();
  registerFresh()(app, { sendError: (res, error) => { throw error; } });
  const { db, calls } = fakeDb({ data: { upload_id: UUID_A, path: `t1/${UUID_A}` } });

  const req = { tenantId: 't1', db, body: { name: 'contract.pdf', size: 1024 } };
  let status, body;
  const res = { status: (s) => { status = s; return res; }, json: (b) => { body = b; } };

  const handler = app.routes.find((r) => r.method === 'post' && r.path === '/uploads').handler;
  await handler(req, res);

  assert.equal(status, 201);
  assert.deepEqual(body, { upload_id: UUID_A, path: `t1/${UUID_A}` });
  assert.equal(calls[0].name, 'upload_start');
  assert.equal(calls[0].params.p_name, 'contract.pdf');
  assert.equal(calls[0].params.p_size, 1024);
});

test('POST /uploads rejects an oversized file as 400 without calling the database', async () => {
  const app = fakeApp();
  let sentError = null;
  registerFresh()(app, { sendError: (res, error) => { sentError = error; } });
  const { db, calls } = fakeDb();

  const req = { tenantId: 't1', db, body: { name: 'big.zip', size: 50 * 1024 * 1024 } };
  const res = { status: () => res, json: () => {} };
  const handler = app.routes.find((r) => r.method === 'post' && r.path === '/uploads').handler;
  await handler(req, res);

  assert.equal(sentError.status, 400);
  assert.equal(calls.length, 0);
});

test('POST /uploads/:uploadId/finish with a document_id forwards it, creating a new version', async () => {
  const app = fakeApp();
  registerFresh()(app, { sendError: (res, error) => { throw error; } });
  const { db, calls } = fakeDb({ data: { id: UUID_B, version: 3 } });

  const req = {
    tenantId: 't1',
    db,
    params: { uploadId: UUID_A },
    body: { document_id: UUID_B, note: 'Fixed the typo' }
  };
  let status, body;
  const res = { status: (s) => { status = s; return res; }, json: (b) => { body = b; } };

  const handler = app.routes.find((r) => r.method === 'post' && r.path === '/uploads/:uploadId/finish').handler;
  await handler(req, res);

  assert.equal(status, 201);
  assert.deepEqual(body, { id: UUID_B, version: 3 });
  assert.equal(calls[0].name, 'upload_finish');
  assert.equal(calls[0].params.p_upload, UUID_A);
  assert.equal(calls[0].params.p_data.document_id, UUID_B);
  assert.equal(calls[0].params.p_data.note, 'Fixed the typo');
});

test('POST /uploads/:uploadId/finish rejects a malformed upload id as 404 without calling the database', async () => {
  const app = fakeApp();
  let sentError = null;
  registerFresh()(app, { sendError: (res, error) => { sentError = error; } });
  const { db, calls } = fakeDb();

  const req = { tenantId: 't1', db, params: { uploadId: 'not-a-uuid' }, body: {} };
  const res = { status: () => res, json: () => {} };
  const handler = app.routes.find((r) => r.method === 'post' && r.path === '/uploads/:uploadId/finish').handler;
  await handler(req, res);

  assert.equal(sentError.status, 404);
  assert.equal(calls.length, 0);
});

test('GET /documents/:documentId/versions forwards the document id to docs.version_list', async () => {
  const app = fakeApp();
  registerFresh()(app, { sendError: (res, error) => { throw error; } });
  const { db, calls } = fakeDb({ data: [{ version: 2 }, { version: 1 }] });

  const req = { tenantId: 't1', db, params: { documentId: UUID_A } };
  let body;
  const res = { json: (b) => { body = b; } };
  const handler = app.routes.find((r) => r.method === 'get' && r.path === '/documents/:documentId/versions').handler;
  await handler(req, res);

  assert.deepEqual(body, [{ version: 2 }, { version: 1 }]);
  assert.equal(calls[0].name, 'version_list');
  assert.equal(calls[0].params.p_document, UUID_A);
});

test('POST /documents/:documentId/version-approvals forwards distinct approvers to docs.version_approval_start', async () => {
  const app = fakeApp();
  registerFresh()(app, { sendError: (res, error) => { throw error; } });
  const { db, calls } = fakeDb({ data: 1 });

  const req = { tenantId: 't1', db, params: { documentId: UUID_A }, body: { approver_ids: ['u1', 'u2'] } };
  let status, body;
  const res = { status: (s) => { status = s; return res; }, json: (b) => { body = b; } };
  const handler = app.routes.find(
    (r) => r.method === 'post' && r.path === '/documents/:documentId/version-approvals'
  ).handler;
  await handler(req, res);

  assert.equal(status, 201);
  assert.deepEqual(body, { round: 1 });
  assert.deepEqual(calls[0].params.p_approvers, ['u1', 'u2']);
});

test('POST .../version-approvals rejects duplicate approvers as 400 without calling the database', async () => {
  const app = fakeApp();
  let sentError = null;
  registerFresh()(app, { sendError: (res, error) => { sentError = error; } });
  const { db, calls } = fakeDb();

  const req = { tenantId: 't1', db, params: { documentId: UUID_A }, body: { approver_ids: ['u1', 'u1'] } };
  const res = { status: () => res, json: () => {} };
  const handler = app.routes.find(
    (r) => r.method === 'post' && r.path === '/documents/:documentId/version-approvals'
  ).handler;
  await handler(req, res);

  assert.equal(sentError.status, 400);
  assert.equal(calls.length, 0);
});

test('POST .../decide rejects a rejection with no note as 400 without calling the database', async () => {
  const app = fakeApp();
  let sentError = null;
  registerFresh()(app, { sendError: (res, error) => { sentError = error; } });
  const { db, calls } = fakeDb();

  const req = { tenantId: 't1', db, params: { documentId: UUID_A }, body: { approve: false } };
  const res = { json: () => {} };
  const handler = app.routes.find(
    (r) => r.method === 'post' && r.path === '/documents/:documentId/version-approvals/decide'
  ).handler;
  await handler(req, res);

  assert.equal(sentError.status, 400);
  assert.equal(calls.length, 0);
});

test('POST .../decide forwards an approval with no note as null, not the string "undefined"', async () => {
  const app = fakeApp();
  registerFresh()(app, { sendError: (res, error) => { throw error; } });
  const { db, calls } = fakeDb({ data: 'approved' });

  const req = { tenantId: 't1', db, params: { documentId: UUID_A }, body: { approve: true } };
  const res = { json: () => {} };
  const handler = app.routes.find(
    (r) => r.method === 'post' && r.path === '/documents/:documentId/version-approvals/decide'
  ).handler;
  await handler(req, res);

  assert.equal(calls[0].params.p_approve, true);
  assert.equal(calls[0].params.p_note, null);
});
