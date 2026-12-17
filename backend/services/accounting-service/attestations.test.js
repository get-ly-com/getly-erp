// Tests for the attestation routes (migration 6411, grc.attestations / grc.attestation_responses).
// No real database: a fake supabase-style query builder stands in, same pattern used by
// audit-comments.test.js and evidence.test.js.
const test = require('node:test');
const assert = require('node:assert/strict');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ATTESTATION_ID = '11111111-1111-1111-1111-111111111111';
const CONTROL_ID = '22222222-2222-2222-2222-222222222222';
const USER_ID = '33333333-3333-3333-3333-333333333333';

function fakeApp() {
  const routes = { get: {}, post: {}, put: {}, delete: {} };
  return {
    get(path, handler) { routes.get[path] = handler; },
    post(path, handler) { routes.post[path] = handler; },
    put(path, handler) { routes.put[path] = handler; },
    delete(path, handler) { routes.delete[path] = handler; },
    routes,
  };
}

function fakeRes() {
  const res = { statusCode: 200, body: null, ended: false };
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => { res.body = body; return res; };
  res.end = () => { res.ended = true; return res; };
  return res;
}

// A minimal, chainable, thenable stand-in for the supabase-js query builder.
function fakeQuery(result, calls) {
  const record = (name, ...args) => { calls.push([name, ...args]); return query; };
  const query = {
    select: (...a) => record('select', ...a),
    eq: (...a) => record('eq', ...a),
    in: (...a) => record('in', ...a),
    order: (...a) => record('order', ...a),
    insert: (...a) => record('insert', ...a),
    upsert: (...a) => record('upsert', ...a),
    maybeSingle: async () => result,
    single: async () => result,
    then: (resolve, reject) => Promise.resolve(result).then(resolve, reject),
  };
  return query;
}

function fakeReq({ resultsByTable = {}, defaultResult = { data: null, error: null }, body = {}, params = {}, query = {}, userId = USER_ID, tenantId = 't1' } = {}) {
  const calls = { from: [] };
  const req = {
    tenantId,
    userId,
    body,
    params,
    query,
    db: {
      schema(name) {
        assert.equal(name, 'grc');
        return {
          from(table) {
            const tableCalls = [];
            calls.from.push({ table, calls: tableCalls });
            const result = resultsByTable[table] !== undefined ? resultsByTable[table] : defaultResult;
            return fakeQuery(result, tableCalls);
          },
        };
      },
    },
  };
  return { req, calls };
}

function register(options) {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./attestations')(app, { sendError, UUID });
  const { req, calls } = fakeReq(options);
  return { app, req, calls, sendError };
}

// --- GET /attestations ---

test('GET /attestations lists requests, most urgent due date first, with overdue and my_response attached', async () => {
  const row = { id: ATTESTATION_ID, title: 'Q3 SOX attestation', due_on: '2026-01-01' };
  const { app, req, calls } = register({
    resultsByTable: {
      attestations: { data: [row], error: null },
      attestation_responses: { data: [{ attestation_id: ATTESTATION_ID, answer: 'confirmed' }], error: null },
    },
  });
  const res = fakeRes();
  await app.routes.get['/attestations'](req, res);
  assert.equal(calls.from[0].table, 'attestations');
  assert.equal(res.body.length, 1);
  assert.equal(res.body[0].overdue, true);
  assert.deepEqual(res.body[0].my_response, { attestation_id: ATTESTATION_ID, answer: 'confirmed' });
});

test('GET /attestations?overdue=true filters to only overdue requests', async () => {
  const past = { id: ATTESTATION_ID, due_on: '2020-01-01' };
  const future = { id: CONTROL_ID, due_on: '2099-01-01' };
  const { app, req } = register({
    query: { overdue: 'true' },
    resultsByTable: { attestations: { data: [past, future], error: null }, attestation_responses: { data: [], error: null } },
  });
  const res = fakeRes();
  await app.routes.get['/attestations'](req, res);
  assert.equal(res.body.length, 1);
  assert.equal(res.body[0].id, ATTESTATION_ID);
});

test('GET /attestations forwards a database error through sendError', async () => {
  const { app, req } = register({ resultsByTable: { attestations: { data: null, error: { message: 'boom' } } } });
  const res = fakeRes();
  await app.routes.get['/attestations'](req, res);
  assert.equal(res.statusCode, 400);
  assert.deepEqual(res.body, { error: 'boom' });
});

// --- GET /attestations/:id ---

test('GET /attestations/:id rejects a malformed id before touching the database', async () => {
  const { app, req, calls } = register({ params: { id: 'nope' } });
  const res = fakeRes();
  await app.routes.get['/attestations/:id'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('GET /attestations/:id returns 404 when the attestation does not exist for this tenant', async () => {
  const { app, req } = register({
    params: { id: ATTESTATION_ID },
    resultsByTable: { attestations: { data: null, error: null } },
  });
  const res = fakeRes();
  await app.routes.get['/attestations/:id'](req, res);
  assert.equal(res.statusCode, 404);
});

test('GET /attestations/:id returns the attestation with its visible responses', async () => {
  const attestation = { id: ATTESTATION_ID, title: 'Q3 SOX attestation', due_on: null };
  const response = { id: 'r1', attestation_id: ATTESTATION_ID, user_id: USER_ID, answer: 'confirmed' };
  const { app, req } = register({
    params: { id: ATTESTATION_ID },
    resultsByTable: {
      attestations: { data: attestation, error: null },
      attestation_responses: { data: [response], error: null },
    },
  });
  const res = fakeRes();
  await app.routes.get['/attestations/:id'](req, res);
  assert.equal(res.statusCode, 200);
  assert.equal(res.body.overdue, false);
  assert.deepEqual(res.body.responses, [response]);
});

// --- POST /attestations ---

test('POST /attestations rejects invalid input before touching the database', async () => {
  const { app, req, calls } = register({ body: { title: '' } });
  const res = fakeRes();
  await app.routes.post['/attestations'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /attestations returns 404 when control_id does not belong to this tenant', async () => {
  const { app, req, calls } = register({
    body: { title: 'Q3 SOX attestation', statement: 'We attest...', control_id: CONTROL_ID },
    resultsByTable: { controls: { data: null, error: null } },
  });
  const res = fakeRes();
  await app.routes.post['/attestations'](req, res);
  assert.equal(calls.from[0].table, 'controls');
  assert.equal(res.statusCode, 404);
});

test('POST /attestations creates a request with a 201', async () => {
  const row = { id: ATTESTATION_ID, title: 'Q3 SOX attestation', statement: 'We attest...', tenant_id: 't1' };
  const { app, req, calls } = register({
    body: { title: ' Q3 SOX attestation ', statement: ' We attest... ', due_on: '2027-01-01', control_id: CONTROL_ID },
    resultsByTable: {
      controls: { data: { id: CONTROL_ID }, error: null },
      attestations: { data: [row], error: null },
    },
  });
  const res = fakeRes();
  await app.routes.post['/attestations'](req, res);
  const insertCall = calls.from[1].calls.find((c) => c[0] === 'insert');
  assert.equal(insertCall[1][0].tenant_id, 't1');
  assert.equal(insertCall[1][0].title, 'Q3 SOX attestation');
  assert.equal(insertCall[1][0].statement, 'We attest...');
  assert.equal(insertCall[1][0].control_id, CONTROL_ID);
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, row);
});

test('POST /attestations creates a request with no control_id', async () => {
  const row = { id: ATTESTATION_ID, title: 'General attestation' };
  const { app, req, calls } = register({
    body: { title: 'General attestation', statement: 'We attest...' },
    resultsByTable: { attestations: { data: [row], error: null } },
  });
  const res = fakeRes();
  await app.routes.post['/attestations'](req, res);
  assert.equal(calls.from[0].table, 'attestations');
  const insertCall = calls.from[0].calls.find((c) => c[0] === 'insert');
  assert.equal(insertCall[1][0].control_id, null);
  assert.equal(res.statusCode, 201);
});

// --- POST /attestations/:id/responses ---

test('POST /attestations/:id/responses rejects a malformed attestation id before touching the database', async () => {
  const { app, req, calls } = register({ params: { id: 'nope' }, body: { answer: 'confirmed' } });
  const res = fakeRes();
  await app.routes.post['/attestations/:id/responses'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /attestations/:id/responses returns 404 when the attestation does not exist', async () => {
  const { app, req, calls } = register({
    params: { id: ATTESTATION_ID },
    body: { answer: 'confirmed' },
    resultsByTable: { attestations: { data: null, error: null } },
  });
  const res = fakeRes();
  await app.routes.post['/attestations/:id/responses'](req, res);
  assert.equal(calls.from[0].table, 'attestations');
  assert.equal(res.statusCode, 404);
});

test('POST /attestations/:id/responses rejects a decline with no note', async () => {
  const { app, req, calls } = register({
    params: { id: ATTESTATION_ID },
    body: { answer: 'exception', comment: '' },
    resultsByTable: { attestations: { data: { id: ATTESTATION_ID }, error: null } },
  });
  const res = fakeRes();
  await app.routes.post['/attestations/:id/responses'](req, res);
  assert.equal(calls.from.length, 1, 'does not touch attestation_responses once validation fails');
  assert.equal(res.statusCode, 400);
});

test('POST /attestations/:id/responses upserts the caller\'s own confirmed response with a 201', async () => {
  const row = { id: 'r1', attestation_id: ATTESTATION_ID, user_id: USER_ID, answer: 'confirmed' };
  const { app, req, calls } = register({
    params: { id: ATTESTATION_ID },
    body: { answer: 'confirmed' },
    resultsByTable: {
      attestations: { data: { id: ATTESTATION_ID }, error: null },
      attestation_responses: { data: [row], error: null },
    },
  });
  const res = fakeRes();
  await app.routes.post['/attestations/:id/responses'](req, res);
  const upsertCall = calls.from[1].calls.find((c) => c[0] === 'upsert');
  assert.equal(upsertCall[1][0].user_id, USER_ID);
  assert.equal(upsertCall[1][0].attestation_id, ATTESTATION_ID);
  assert.equal(upsertCall[1][0].answer, 'confirmed');
  assert.deepEqual(upsertCall[2], { onConflict: 'attestation_id,user_id' });
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, row);
});

test('POST /attestations/:id/responses accepts a decline with a note', async () => {
  const row = { id: 'r2', attestation_id: ATTESTATION_ID, user_id: USER_ID, answer: 'exception', comment: 'Not yet renewed.' };
  const { app, req, calls } = register({
    params: { id: ATTESTATION_ID },
    body: { answer: 'exception', comment: 'Not yet renewed.' },
    resultsByTable: {
      attestations: { data: { id: ATTESTATION_ID }, error: null },
      attestation_responses: { data: [row], error: null },
    },
  });
  const res = fakeRes();
  await app.routes.post['/attestations/:id/responses'](req, res);
  const upsertCall = calls.from[1].calls.find((c) => c[0] === 'upsert');
  assert.equal(upsertCall[1][0].answer, 'exception');
  assert.equal(upsertCall[1][0].comment, 'Not yet renewed.');
  assert.equal(res.statusCode, 201);
});

test('a database error on upsert is forwarded through sendError, not thrown', async () => {
  const { app, req } = register({
    params: { id: ATTESTATION_ID },
    body: { answer: 'confirmed' },
    resultsByTable: {
      attestations: { data: { id: ATTESTATION_ID }, error: null },
      attestation_responses: { data: null, error: { message: 'boom' } },
    },
  });
  const res = fakeRes();
  await app.routes.post['/attestations/:id/responses'](req, res);
  assert.equal(res.statusCode, 400);
  assert.deepEqual(res.body, { error: 'boom' });
});
