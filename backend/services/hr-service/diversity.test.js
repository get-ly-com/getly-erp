// Route-load smoke test: a fake Express app records every route registered, with no real server or
// database. Confirms diversity.js wires up the report and self-id routes without throwing, and that
// every one lives under /diversity.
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

test('register wires up every diversity route under /diversity', () => {
  const app = fakeApp();
  const register = require('./diversity');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  register(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /diversity/report'));
  assert.ok(paths.includes('post /diversity/self-id'));
  assert.equal(app.routes.length, 2);
  app.routes.forEach((r) => assert.match(r.path, /^\/diversity\//));
});
