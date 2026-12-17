// Route-load smoke test: a fake Express app records every route registered, with no real server or
// database. Confirms contracts.js wires up its routes (repository, approvals, e-sign linking,
// versions, clause library, obligations) without throwing.
const test = require('node:test');
const assert = require('node:assert/strict');

function fakeApp() {
  const routes = [];
  const app = {};
  ['get', 'post', 'put', 'delete'].forEach((method) => {
    app[method] = (path) => routes.push({ method, path });
  });
  app.routes = routes;
  return app;
}

test('registerContracts registers the repository, approval, e-sign, version, clause and obligation routes', () => {
  const app = fakeApp();
  const registerContracts = require('./contracts');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  registerContracts(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /contracts'));
  assert.ok(paths.includes('post /contracts'));
  assert.ok(paths.includes('get /contracts/:id'));
  assert.ok(paths.includes('put /contracts/:id'));
  assert.ok(paths.includes('delete /contracts/:id'));
  assert.ok(paths.includes('post /contracts/:id/submit'));
  assert.ok(paths.includes('post /contracts/:id/decide'));
  assert.ok(paths.includes('post /contracts/:id/status'));
  assert.ok(paths.includes('get /contracts/:id/versions'));
  assert.ok(paths.includes('post /contracts/:id/versions/:version/restore'));
  assert.ok(paths.includes('get /contracts/clauses'));
  assert.ok(paths.includes('post /contracts/clauses'));
  assert.ok(paths.includes('get /contracts/:id/clauses'));
  assert.ok(paths.includes('post /contracts/:id/clauses'));
  assert.ok(paths.includes('delete /contracts/:id/clauses/:clauseId'));
  assert.ok(paths.includes('get /contracts/obligations'));
  assert.ok(paths.includes('post /contracts/obligations/:id/complete'));
  assert.ok(paths.includes('delete /contracts/obligations/:id'));
  assert.ok(paths.includes('get /contracts/:id/obligations'));
  assert.ok(paths.includes('post /contracts/:id/obligations'));
  assert.equal(app.routes.length, 20);
});
