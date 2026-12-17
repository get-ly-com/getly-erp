// Risk scenario modeling routes: CRUD for grc.risk_scenarios (migration
// 6392_risk_scenario_modeling.sql) plus a comparison endpoint that ranks a risk's saved scenarios
// by cost-effectiveness. The ranking math itself lives in ./risk-scenario-calc.js (no DB access
// there, unit-testable on its own) -- this file only loads rows and calls it.
//
// RLS roles: owner/admin/accountant/viewer can read, owner/admin/accountant can write, owner/admin
// can delete (matching the grc.risk_scenarios policies in the migration).
const { parseScenarioInput, compareScenarios, RiskScenarioError } = require('./risk-scenario-calc');

const SCENARIO_FIELDS = 'id, tenant_id, risk_id, name, mitigation_description, estimated_cost, '
  + 'likelihood, impact, score, status, created_by, created_at, updated_at';

module.exports = function registerRiskScenario(app, { sendError, UUID }) {
  const grc = (req) => req.db.schema('grc');
  const risks = (req) => grc(req).from('risks');
  const scenarios = (req) => grc(req).from('risk_scenarios');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  const requireUuid = (value, label) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${label}`);
    return value;
  };

  const loadRisk = async (req, riskId) => {
    const { data, error } = await risks(req).select('id, residual_likelihood, residual_impact')
      .eq('tenant_id', req.tenantId).eq('id', riskId).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Risk not found');
    return data;
  };

  // ---------- scenarios for one risk ----------

  app.get('/governance/risks/:riskId/scenarios', async (req, res) => {
    try {
      const riskId = requireUuid(req.params.riskId, 'risk id');
      await loadRisk(req, riskId);
      const { data, error } = await scenarios(req).select(SCENARIO_FIELDS)
        .eq('tenant_id', req.tenantId).eq('risk_id', riskId).order('created_at');
      if (error) throw error;
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/governance/risks/:riskId/scenarios', async (req, res) => {
    try {
      const riskId = requireUuid(req.params.riskId, 'risk id');
      await loadRisk(req, riskId);
      const values = parseScenarioInput(req.body);
      const { data, error } = await scenarios(req).insert([{ tenant_id: req.tenantId, risk_id: riskId, ...values }])
        .select(SCENARIO_FIELDS);
      if (error) throw error;
      res.status(201).json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/governance/risks/:riskId/scenarios/:id', async (req, res) => {
    try {
      const riskId = requireUuid(req.params.riskId, 'risk id');
      const id = requireUuid(req.params.id, 'scenario id');
      const values = parseScenarioInput(req.body);
      const { data, error } = await scenarios(req)
        .update({ ...values, updated_at: new Date().toISOString() })
        .eq('tenant_id', req.tenantId).eq('risk_id', riskId).eq('id', id)
        .select(SCENARIO_FIELDS);
      if (error) throw error;
      if (!data.length) throw notFound('Scenario not found');
      res.json(data[0]);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/governance/risks/:riskId/scenarios/:id', async (req, res) => {
    try {
      const riskId = requireUuid(req.params.riskId, 'risk id');
      const id = requireUuid(req.params.id, 'scenario id');
      const { data, error } = await scenarios(req).delete()
        .eq('tenant_id', req.tenantId).eq('risk_id', riskId).eq('id', id)
        .select('id');
      if (error) throw error;
      if (!data.length) throw notFound('Scenario not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------- cost-effectiveness comparison across a risk's saved scenarios ----------

  app.get('/governance/risks/:riskId/scenarios/comparison', async (req, res) => {
    try {
      const riskId = requireUuid(req.params.riskId, 'risk id');
      const risk = await loadRisk(req, riskId);
      const { data, error } = await scenarios(req).select(SCENARIO_FIELDS)
        .eq('tenant_id', req.tenantId).eq('risk_id', riskId).order('created_at');
      if (error) throw error;

      const result = compareScenarios({ risk, scenarios: data || [] });
      res.json({ risk_id: riskId, ...result });
    } catch (error) {
      if (error instanceof RiskScenarioError) { sendError(res, error); return; }
      sendError(res, error);
    }
  });
};
