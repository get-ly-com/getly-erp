// Route-load smoke test: a fake Express app records every route registered, with no real server or
// database. Confirms target-costing.js wires up its routes without throwing.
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

test('registerTargetCosting registers the dashboard, save and delete routes', () => {
  const app = fakeApp();
  const registerTargetCosting = require('./target-costing');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  registerTargetCosting(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /target-costing'));
  assert.ok(paths.includes('post /target-costing'));
  assert.ok(paths.includes('delete /target-costing/:id'));
  assert.equal(app.routes.length, 3);
});
