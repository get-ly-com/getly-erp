// Vendor contract management (Procurement gap register, MEDIUM priority, migration 6372).
// procure.purchase_contracts already holds vendor pricing terms, spend caps, notice_days and
// auto_renews, and procure.purchase_contracts_list() already flags a contract that is inside its own
// notice window. Procurement itself had no HTTP routes at all before this file: these are the first.
// The one genuinely missing piece was proactive renewal/notice-window alerting (see migration 6372's
// procure.purchase_contract_alerts(), run nightly by cron, and procure.purchase_contract_alerts_run()
// for an on-demand run from this file). The renewal-window math below is pure and unit tested in
// ./procurement-contracts-calc.test.js; this file only wires it to the existing database functions.
const {
  parseAsOf,
  partitionRenewals,
  validatePurchaseContract,
} = require('./procurement-contracts-calc');

const todayIso = () => new Date().toISOString().slice(0, 10);

module.exports = function registerProcurementContracts(app, { sendError, UUID }) {
  const procure = (req) => req.db.schema('procure');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const asBadRequest = (fn) => {
    try {
      return fn();
    } catch (error) {
      throw badRequest(error.message);
    }
  };

  // procure.*'s own gate functions raise plain messages: a role/membership failure or a missing row
  // both come back as Postgres error P0001. Treat "not found" as 404 and anything else (role refusals,
  // validation inside the function) as 400 -- the caller's mistake, not a server error.
  const fromRpcError = (error) => {
    if (error?.code === 'P0001') {
      const status = /not found$/i.test(error.message || '') ? 404 : 400;
      return Object.assign(new Error(error.message), { status });
    }
    return error;
  };

  const callRpc = async (req, name, params) => {
    const { data, error } = await procure(req).rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw fromRpcError(error);
    return data;
  };

  const requireId = (value, label) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${label} id`);
    return value;
  };

  // The jsonb list already carries vendor name, spend, used_pct and its own display flag; this is the
  // read path for the contract repository screen.
  app.get('/procurement/contracts', async (req, res) => {
    try {
      const data = await callRpc(req, 'purchase_contracts_list', {});
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Renewal/notice-window alerting, read side: buckets the same contracts by renewal urgency.
  // notice_missed and ending_soon are what a "renewals due" widget should lead with.
  app.get('/procurement/contracts/renewals', async (req, res) => {
    try {
      const asOf = asBadRequest(() => parseAsOf(req.query.as_of, todayIso()));
      const listed = await callRpc(req, 'purchase_contracts_list', {});
      const buckets = partitionRenewals(listed.contracts || [], asOf);
      res.json({
        as_of: asOf,
        currency: listed.currency,
        notice_missed: buckets.notice_missed,
        ending_soon: buckets.ending_soon,
        counts: {
          notice_missed: buckets.notice_missed.length,
          ending_soon: buckets.ending_soon.length,
          ended: buckets.ended.length,
          active: buckets.active.length,
        },
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Runs the renewal/notice-window alert sweep for this tenant right now, instead of waiting for the
  // nightly cron job. Gated to owner/admin/accountant inside procure.purchase_contract_alerts_run().
  app.post('/procurement/contracts/alerts/run', async (req, res) => {
    try {
      const summary = await callRpc(req, 'purchase_contract_alerts_run', {});
      res.json(summary);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/procurement/contracts', async (req, res) => {
    try {
      const data = asBadRequest(() => validatePurchaseContract(req.body || {}));
      const id = await callRpc(req, 'purchase_contract_save', {
        p_id: null,
        p_data: { ...data, vendor_id: req.body?.vendor_id },
      });
      res.status(201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/procurement/contracts/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      const data = asBadRequest(() => validatePurchaseContract(req.body || {}));
      await callRpc(req, 'purchase_contract_save', {
        p_id: id,
        p_data: { ...data, vendor_id: req.body?.vendor_id },
      });
      res.json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/procurement/contracts/:id/end', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'contract');
      await callRpc(req, 'purchase_contract_end', { p_id: id });
      res.json({ ended: id });
    } catch (error) {
      sendError(res, error);
    }
  });
};
