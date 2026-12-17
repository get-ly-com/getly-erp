// Route-load smoke test: a fake Express app records every route registered, with no real server
// or database. Confirms resource-match.js wires up its routes without throwing.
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

test('registerResourceMatch registers the resource-match routes', () => {
  const app = fakeApp();
  const registerResourceMatch = require('./resource-match');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  registerResourceMatch(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /resource-match/tasks/:id/requirements'));
  assert.ok(paths.includes('put /resource-match/tasks/:id/requirements'));
  assert.ok(paths.includes('get /resource-match/tasks/:id/candidates'));
  assert.ok(paths.includes('get /resource-match/portfolio'));
  app.routes.forEach((r) => assert.match(r.path, /^\/resource-match/));
});
