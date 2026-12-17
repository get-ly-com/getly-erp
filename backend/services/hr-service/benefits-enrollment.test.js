// Route-load smoke test plus direct handler tests: a fake Express app records every route
// registered (with its handler) and a fake req.db stands in for Supabase so no real server or
// database is needed. Confirms benefits-enrollment.js wires up every route under /benefits, and
// that each handler validates input and calls the right comp.* RPC with the right arguments.
const test = require('node:test');
const assert = require('node:assert/strict');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const TENANT = '11111111-1111-1111-1111-111111111111';
const WINDOW = '22222222-2222-2222-2222-222222222222';
const DEP = '33333333-3333-3333-3333-333333333333';

function fakeApp() {
  const routes = [];
  const app = {};
  ['get', 'post', 'put', 'delete'].forEach((method) => {
    app[method] = (path, handler) => routes.push({ method, path, handler });
  });
  app.routes = routes;
  app.find = (method, path) => routes.find((r) => r.method === method && r.path === path);
  return app;
}

function fakeReq({ body, params, rpcResult, rpcError } = {}) {
  const calls = [];
  return {
    req: {
      tenantId: TENANT,
      body: body || {},
      params: params || {},
      db: {
        schema(name) {
          assert.equal(name, 'comp');
          return {
            rpc(fn, args) {
              calls.push({ fn, args });
              return Promise.resolve(rpcError ? { data: null, error: rpcError } : { data: rpcResult, error: null });
            }
          };
        }
      }
    },
    calls
  };
}

function fakeRes() {
  return {
    statusCode: 200,
    body: undefined,
    status(code) { this.statusCode = code; return this; },
    json(payload) { this.body = payload; return this; }
  };
}

function registered() {
  const app = fakeApp();
  const register = require('./benefits-enrollment');
  const errors = [];
  register(app, { sendError: (res, error) => errors.push(error), UUID });
  return { app, errors };
}

test('register wires up every benefits route under /benefits', () => {
  const { app } = registered();
  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /benefits/my'));
  assert.ok(paths.includes('post /benefits/advise'));
  assert.ok(paths.includes('post /benefits/windows/:id/enrol'));
  assert.ok(paths.includes('post /benefits/windows/:id/waive'));
  assert.equal(app.routes.length, 4);
  app.routes.forEach((r) => assert.match(r.path, /^\/benefits\//));
});

test('GET /benefits/my calls comp.my_benefits with the tenant', async () => {
  const { app } = registered();
  const { req, calls } = fakeReq({ rpcResult: { employee: true, windows: [] } });
  const res = fakeRes();
  await app.find('get', '/benefits/my').handler(req, res);
  assert.deepEqual(calls, [{ fn: 'my_benefits', args: { p_tenant: TENANT } }]);
  assert.deepEqual(res.body, { employee: true, windows: [] });
});

test('POST /benefits/advise defaults cover and usage, and forwards the answers', async () => {
  const { app } = registered();
  const { req, calls } = fakeReq({ body: {}, rpcResult: { employee: true, options: [] } });
  const res = fakeRes();
  await app.find('post', '/benefits/advise').handler(req, res);
  assert.deepEqual(calls, [{ fn: 'bn8113_advise', args: { p_tenant: TENANT, p_answers: { cover: 'me', usage: 'medium' } } }]);
});

test('POST /benefits/advise rejects an unknown cover choice', async () => {
  const { app, errors } = registered();
  const { req } = fakeReq({ body: { cover: 'everyone' } });
  const res = fakeRes();
  await app.find('post', '/benefits/advise').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 400);
});

test('POST /benefits/advise rejects a negative budget', async () => {
  const { app, errors } = registered();
  const { req } = fakeReq({ body: { budget: -5 } });
  const res = fakeRes();
  await app.find('post', '/benefits/advise').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 400);
});

test('POST /benefits/advise passes a valid budget through as a number', async () => {
  const { app } = registered();
  const { req, calls } = fakeReq({ body: { cover: 'family', usage: 'high', budget: '250' }, rpcResult: {} });
  const res = fakeRes();
  await app.find('post', '/benefits/advise').handler(req, res);
  assert.deepEqual(calls[0].args.p_answers, { cover: 'family', usage: 'high', budget: 250 });
});

test('POST /benefits/windows/:id/enrol calls comp.my_enrol with tier and dependants', async () => {
  const { app } = registered();
  const { req, calls } = fakeReq({ params: { id: WINDOW }, body: { tier: 'family', dependants: [DEP] }, rpcResult: 'new-id' });
  const res = fakeRes();
  await app.find('post', '/benefits/windows/:id/enrol').handler(req, res);
  assert.deepEqual(calls, [{ fn: 'my_enrol', args: { p_tenant: TENANT, p_window: WINDOW, p_tier: 'family', p_dependants: [DEP] } }]);
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, { id: 'new-id' });
});

test('POST /benefits/windows/:id/enrol rejects a bad window id', async () => {
  const { app, errors } = registered();
  const { req } = fakeReq({ params: { id: 'not-a-uuid' }, body: { tier: 'employee' } });
  const res = fakeRes();
  await app.find('post', '/benefits/windows/:id/enrol').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 400);
});

test('POST /benefits/windows/:id/enrol rejects a missing tier', async () => {
  const { app, errors } = registered();
  const { req } = fakeReq({ params: { id: WINDOW }, body: {} });
  const res = fakeRes();
  await app.find('post', '/benefits/windows/:id/enrol').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 400);
});

test('POST /benefits/windows/:id/enrol rejects a dependant id that is not a uuid', async () => {
  const { app, errors } = registered();
  const { req } = fakeReq({ params: { id: WINDOW }, body: { tier: 'family', dependants: ['nope'] } });
  const res = fakeRes();
  await app.find('post', '/benefits/windows/:id/enrol').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 400);
});

test('POST /benefits/windows/:id/waive calls comp.my_waive with the reason', async () => {
  const { app } = registered();
  const { req, calls } = fakeReq({ params: { id: WINDOW }, body: { reason: 'Covered by a spouse plan' }, rpcResult: null });
  const res = fakeRes();
  await app.find('post', '/benefits/windows/:id/waive').handler(req, res);
  assert.deepEqual(calls, [{ fn: 'my_waive', args: { p_tenant: TENANT, p_window: WINDOW, p_reason: 'Covered by a spouse plan' } }]);
  assert.deepEqual(res.body, { success: true });
});

test('a database error from the RPC is handed to sendError, not thrown', async () => {
  const { app, errors } = registered();
  const dbError = new Error('You are not eligible for this plan');
  const { req } = fakeReq({ params: { id: WINDOW }, body: { tier: 'employee' }, rpcError: dbError });
  const res = fakeRes();
  await app.find('post', '/benefits/windows/:id/enrol').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0], dbError);
});
