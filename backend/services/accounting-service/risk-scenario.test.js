// Route-load smoke test: a fake Express app records every route registered, with no real server
// or database. Confirms risk-scenario.js wires up CRUD plus the comparison endpoint without
// throwing, and that every route lives under /governance/risks/:riskId/scenarios.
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

test('registerRiskScenario registers CRUD and comparison routes under /governance/risks', () => {
  const app = fakeApp();
  const registerRiskScenario = require('./risk-scenario');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  registerRiskScenario(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /governance/risks/:riskId/scenarios'));
  assert.ok(paths.includes('post /governance/risks/:riskId/scenarios'));
  assert.ok(paths.includes('put /governance/risks/:riskId/scenarios/:id'));
  assert.ok(paths.includes('delete /governance/risks/:riskId/scenarios/:id'));
  assert.ok(paths.includes('get /governance/risks/:riskId/scenarios/comparison'));
  app.routes.forEach((r) => assert.match(r.path, /^\/governance\/risks\/:riskId\/scenarios/));
});
