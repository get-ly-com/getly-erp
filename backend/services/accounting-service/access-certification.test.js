// Route-load smoke test: a fake Express app records every route registered, with no real server or
// database. Confirms access-certification.js wires up the overdue, certify and on-demand sweep
// routes (migration 6400, NOT yet applied live) without throwing.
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

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

test('registerAccessCertification registers the overdue, certify and alert-sweep routes', () => {
  const app = fakeApp();
  const registerAccessCertification = require('./access-certification');
  registerAccessCertification(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /access-certification/overdue'));
  assert.ok(paths.includes('post /access-certification/:userId/certify'));
  assert.ok(paths.includes('post /access-certification/overdue/alerts/run'));
});

test('GET /access-certification/overdue calls compliance.access_certification_overdue and ranks the result', async () => {
  const routes = {};
  const app = {
    get: (path, fn) => { routes[`get ${path}`] = fn; },
    post: (path, fn) => { routes[`post ${path}`] = fn; },
  };
  const registerAccessCertification = require('./access-certification');
  registerAccessCertification(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const rpcCalls = [];
  const req = {
    tenantId: 'tenant-1',
    db: {
      schema: () => ({
        rpc: async (name, params) => {
          rpcCalls.push({ name, params });
          return {
            data: [
              { user_id: 'b', role: 'viewer', next_due: '2026-12-01' },
              { user_id: 'a', role: 'admin', next_due: '2026-12-10' },
            ],
            error: null,
          };
        },
      }),
    },
  };
  let jsonBody = null;
  const res = { json: (body) => { jsonBody = body; } };
  await routes['get /access-certification/overdue'](req, res);

  assert.equal(rpcCalls.length, 1);
  assert.equal(rpcCalls[0].name, 'access_certification_overdue');
  assert.equal(rpcCalls[0].params.p_tenant, 'tenant-1');
  assert.ok(Array.isArray(jsonBody));
  // 2026-12-01 is more overdue than 2026-12-10, so user "b" leads the ranked list.
  assert.equal(jsonBody[0].user_id, 'b');
  assert.equal(jsonBody[1].user_id, 'a');
});

test('POST /access-certification/:userId/certify rejects a malformed member id before calling the RPC', async () => {
  const routes = {};
  const app = {
    get: (path, fn) => { routes[`get ${path}`] = fn; },
    post: (path, fn) => { routes[`post ${path}`] = fn; },
  };
  const registerAccessCertification = require('./access-certification');
  registerAccessCertification(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  let rpcCalled = false;
  const req = {
    tenantId: 'tenant-1',
    params: { userId: 'not-a-uuid' },
    db: { schema: () => ({ rpc: async () => { rpcCalled = true; return { data: null, error: null }; } }) },
  };
  const res = { status: () => res, json: () => {}, sentError: null };
  await routes['post /access-certification/:userId/certify'](req, res);

  assert.equal(rpcCalled, false);
  assert.equal(res.sentError.status, 400);
});

test('POST /access-certification/:userId/certify calls compliance.access_certify with the member id', async () => {
  const routes = {};
  const app = {
    get: (path, fn) => { routes[`get ${path}`] = fn; },
    post: (path, fn) => { routes[`post ${path}`] = fn; },
  };
  const registerAccessCertification = require('./access-certification');
  registerAccessCertification(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const rpcCalls = [];
  const memberId = '11111111-1111-1111-1111-111111111111';
  const req = {
    tenantId: 'tenant-1',
    params: { userId: memberId },
    db: {
      schema: () => ({
        rpc: async (name, params) => {
          rpcCalls.push({ name, params });
          return { data: { id: 'cert-1', user_id: memberId }, error: null };
        },
      }),
    },
  };
  let statusCode = null;
  let jsonBody = null;
  const res = { status: (code) => { statusCode = code; return res; }, json: (body) => { jsonBody = body; } };
  await routes['post /access-certification/:userId/certify'](req, res);

  assert.equal(rpcCalls.length, 1);
  assert.equal(rpcCalls[0].name, 'access_certify');
  assert.equal(rpcCalls[0].params.p_user, memberId);
  assert.equal(statusCode, 201);
  assert.equal(jsonBody.user_id, memberId);
});

test('a P0001 "Not found" RPC error becomes a 404, any other P0001 becomes a 400', async () => {
  const routes = {};
  const app = { get: (path, fn) => { routes[`get ${path}`] = fn; }, post: (path, fn) => { routes[`post ${path}`] = fn; } };
  const registerAccessCertification = require('./access-certification');
  registerAccessCertification(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const makeReq = (errorMessage) => ({
    tenantId: 'tenant-1',
    db: { schema: () => ({ rpc: async () => ({ data: null, error: { code: 'P0001', message: errorMessage } }) }) },
  });

  const resNotFound = { sentError: null };
  await routes['get /access-certification/overdue'](makeReq('Not found'), resNotFound);
  assert.equal(resNotFound.sentError.status, 404);

  const resRoleRefusal = { sentError: null };
  await routes['get /access-certification/overdue'](makeReq('Only an owner or admin can run the access certification overdue check'), resRoleRefusal);
  assert.equal(resRoleRefusal.sentError.status, 400);
});
