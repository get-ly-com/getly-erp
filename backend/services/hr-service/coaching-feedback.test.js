// Route-load smoke test: a fake Express app records every route registered, with no real server or
// database. Confirms coaching-feedback.js wires up feedback notes and 1:1 coaching routes without
// throwing, and that every one lives under /feedback-notes or /one-on-ones.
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

test('register wires up every coaching-feedback route under /feedback-notes or /one-on-ones', () => {
  const app = fakeApp();
  const register = require('./coaching-feedback');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  register(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /feedback-notes'));
  assert.ok(paths.includes('post /feedback-notes'));
  assert.ok(paths.includes('get /one-on-ones/series'));
  assert.ok(paths.includes('post /one-on-ones/series'));
  assert.ok(paths.includes('put /one-on-ones/series/:id'));
  assert.ok(paths.includes('get /one-on-ones/series/:id/meetings'));
  assert.ok(paths.includes('post /one-on-ones/series/:id/meetings'));
  assert.ok(paths.includes('put /one-on-ones/meetings/:id'));
  assert.ok(paths.includes('post /one-on-ones/meetings/:id/actions'));
  assert.ok(paths.includes('put /one-on-ones/actions/:id'));
  assert.ok(paths.includes('post /one-on-ones/meetings/:id/goal-links'));
  assert.ok(paths.includes('delete /one-on-ones/meetings/:id/goal-links/:goalId'));
  app.routes.forEach((r) => assert.match(r.path, /^\/(feedback-notes|one-on-ones)(\/|$)/));
  assert.equal(app.routes.length, paths.length);
});
