const test = require('node:test');
const assert = require('node:assert/strict');
const { VendorRiskError } = require('./vendor-risk-calc');

function fakeApp() {
  const routes = { get: {}, post: {}, delete: {} };
  return {
    get(path, handler) { routes.get[path] = handler; },
    post(path, handler) { routes.post[path] = handler; },
    delete(path, handler) { routes.delete[path] = handler; },
    routes
  };
}

function fakeRes() {
  const res = { statusCode: 200, body: null, ended: false };
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => { res.body = body; return res; };
  res.end = () => { res.ended = true; return res; };
  return res;
}

function fakeReqWith({ rpcResult = null, rpcError = null, body = {}, params = {} } = {}) {
  const calls = [];
  const req = {
    tenantId: 't1',
    body,
    params,
    db: {
      schema(name) {
        assert.equal(name, 'grc');
        return {
          rpc: async (fn, rpcParams) => {
            calls.push({ fn, rpcParams });
            if (rpcError) return { data: null, error: rpcError };
            return { data: typeof rpcResult === 'function' ? rpcResult(fn, rpcParams) : rpcResult, error: null };
          }
        };
      }
    }
  };
  return { req, calls };
}

function register(rpcOptions) {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./vendor-risk')(app, { sendError });
  const { req, calls } = fakeReqWith(rpcOptions);
  return { app, req, calls, sendError };
}

test('GET /vendor-risk calls grc.vendor_risk with just the tenant', async () => {
  const { app, req, calls } = register({ rpcResult: { profiles: [], stats: {} } });
  const res = fakeRes();
  await app.routes.get['/vendor-risk'](req, res);
  assert.equal(calls[0].fn, 'vendor_risk');
  assert.equal(calls[0].rpcParams.p_tenant, 't1');
  assert.deepEqual(res.body, { profiles: [], stats: {} });
});

test('GET /vendor-risk/profiles/:id rejects a malformed id before calling the database', async () => {
  const { app, req, calls } = register({ params: { id: 'nope' } });
  req.params = { id: 'nope' };
  const res = fakeRes();
  await app.routes.get['/vendor-risk/profiles/:id'](req, res);
  assert.equal(calls.length, 0);
  assert.equal(res.statusCode, 400);
});

test('GET /vendor-risk/profiles/:id calls grc.vendor_risk_detail with a valid id', async () => {
  const id = '11111111-1111-1111-1111-111111111111';
  const { app, req, calls } = register({ rpcResult: { id } });
  req.params = { id };
  const res = fakeRes();
  await app.routes.get['/vendor-risk/profiles/:id'](req, res);
  assert.equal(calls[0].fn, 'vendor_risk_detail');
  assert.equal(calls[0].rpcParams.p_id, id);
});

test('POST /vendor-risk/profiles rejects an invalid criticality without calling the database', async () => {
  const { app, req, calls } = register({ body: { criticality: 'extreme' } });
  req.body = { criticality: 'extreme' };
  const res = fakeRes();
  await app.routes.post['/vendor-risk/profiles'](req, res);
  assert.equal(calls.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /vendor-risk/profiles creates with a 201 when no id is given', async () => {
  const { app, req, calls } = register({ rpcResult: 'new-id', body: { vendor_id: 'v1' } });
  req.body = { vendor_id: 'v1' };
  const res = fakeRes();
  await app.routes.post['/vendor-risk/profiles'](req, res);
  assert.equal(calls[0].fn, 'save_vendor_profile');
  assert.equal(calls[0].rpcParams.p_id, null);
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, { id: 'new-id' });
});

test('POST /vendor-risk/profiles updates with a 200 when an id is given', async () => {
  const id = '11111111-1111-1111-1111-111111111111';
  const { app, req, calls } = register({ rpcResult: id, body: { id, vendor_id: 'v1' } });
  req.body = { id, vendor_id: 'v1' };
  const res = fakeRes();
  await app.routes.post['/vendor-risk/profiles'](req, res);
  assert.equal(calls[0].rpcParams.p_id, id);
  assert.equal(res.statusCode, 200);
});

test('POST /vendor-risk/profiles/:id/review forwards the note and returns the next review date', async () => {
  const id = '11111111-1111-1111-1111-111111111111';
  const { app, req, calls } = register({ rpcResult: '2026-06-01', body: { note: 'Looks fine' } });
  req.params = { id };
  req.body = { note: 'Looks fine' };
  const res = fakeRes();
  await app.routes.post['/vendor-risk/profiles/:id/review'](req, res);
  assert.equal(calls[0].fn, 'review_vendor');
  assert.equal(calls[0].rpcParams.p_note, 'Looks fine');
  assert.deepEqual(res.body, { next_review_on: '2026-06-01' });
});

test('POST /vendor-risk/evidence rejects an unknown kind without calling the database', async () => {
  const { app, req, calls } = register({ body: { profile_id: 'p1', kind: 'bogus' } });
  req.body = { profile_id: 'p1', kind: 'bogus' };
  const res = fakeRes();
  await app.routes.post['/vendor-risk/evidence'](req, res);
  assert.equal(calls.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /vendor-risk/evidence saves a valid compliance document', async () => {
  const { app, req, calls } = register({ rpcResult: 'ev-id', body: { profile_id: 'p1', kind: 'insurance', expires_on: '2027-01-01' } });
  req.body = { profile_id: 'p1', kind: 'insurance', expires_on: '2027-01-01' };
  const res = fakeRes();
  await app.routes.post['/vendor-risk/evidence'](req, res);
  assert.equal(calls[0].fn, 'save_vendor_evidence');
  assert.equal(calls[0].rpcParams.p_data.kind, 'insurance');
  assert.equal(res.statusCode, 201);
});

test('POST /vendor-risk/assessments requires a valid profile id', async () => {
  const { app, req, calls } = register({ body: { profile_id: 'not-a-uuid' } });
  req.body = { profile_id: 'not-a-uuid' };
  const res = fakeRes();
  await app.routes.post['/vendor-risk/assessments'](req, res);
  assert.equal(calls.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /vendor-risk/assessments starts an assessment for a valid profile', async () => {
  const id = '11111111-1111-1111-1111-111111111111';
  const { app, req, calls } = register({ rpcResult: { id: 'a1' }, body: { profile_id: id, method: 'manual' } });
  req.body = { profile_id: id, method: 'manual' };
  const res = fakeRes();
  await app.routes.post['/vendor-risk/assessments'](req, res);
  assert.equal(calls[0].fn, 'start_vendor_assessment');
  assert.equal(calls[0].rpcParams.p_profile, id);
  assert.equal(res.statusCode, 201);
});

test('DELETE /vendor-risk/:kind/:id rejects an unknown kind without calling the database', async () => {
  const id = '11111111-1111-1111-1111-111111111111';
  const { app, req, calls } = register({});
  req.params = { kind: 'bogus', id };
  const res = fakeRes();
  await app.routes.delete['/vendor-risk/:kind/:id'](req, res);
  assert.equal(calls.length, 0);
  assert.equal(res.statusCode, 400);
});

test('DELETE /vendor-risk/:kind/:id deletes a known kind', async () => {
  const id = '11111111-1111-1111-1111-111111111111';
  const { app, req, calls } = register({ rpcResult: { paths: [] } });
  req.params = { kind: 'finding', id };
  const res = fakeRes();
  await app.routes.delete['/vendor-risk/:kind/:id'](req, res);
  assert.equal(calls[0].fn, 'delete_vendor_record');
  assert.equal(calls[0].rpcParams.p_kind, 'finding');
});

test('a database error (e.g. permission denied) is forwarded through sendError, not thrown', async () => {
  const app = fakeApp();
  const sendError = (res, error) => {
    if (error.code === '42501') return res.status(403).json({ error: 'You don’t have access to that' });
    res.status(400).json({ error: error.message });
  };
  require('./vendor-risk')(app, { sendError });
  const { req } = fakeReqWith({ rpcError: { code: '42501', message: 'denied' } });
  const res = fakeRes();
  await app.routes.get['/vendor-risk'](req, res);
  assert.equal(res.statusCode, 403);
});
