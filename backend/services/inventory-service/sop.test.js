// Route-load smoke test: a fake Express app records every route registered, with no real server or
// database. Confirms sop.js wires up its routes without throwing.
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

test('registerSop registers the overview, cycle, step, line and scenario routes', () => {
  const app = fakeApp();
  const registerSop = require('./sop');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  registerSop(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /sop/overview'));
  assert.ok(paths.includes('post /sop/cycles'));
  assert.ok(paths.includes('get /sop/cycles/:id'));
  assert.ok(paths.includes('delete /sop/cycles/:id'));
  assert.ok(paths.includes('put /sop/cycles/:id/steps/:step'));
  assert.ok(paths.includes('post /sop/cycles/:id/steps/:step/signoff'));
  assert.ok(paths.includes('post /sop/cycles/:id/steps/:step/reopen'));
  assert.ok(paths.includes('put /sop/lines/:id'));
  assert.ok(paths.includes('post /sop/cycles/:id/apply-consensus'));
  assert.ok(paths.includes('post /sop/scenarios'));
  assert.equal(app.routes.length, 10);
});
