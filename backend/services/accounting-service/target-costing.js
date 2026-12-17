// Target costing routes, wired onto the REAL live schema: accounting.target_costs, already live in
// production before this file existed. Given a target selling price and a target margin %, the table
// stores the record and accounting.target_costing() backs into the maximum allowable cost, compares it
// with what the item actually costs today (its cost parts if any, else inventory.items.avg_cost) and
// explains the gap.
//
// GET /target-costing is CEO-only (accounting.target_costing calls analytics.ceo_role) -- deliberately
// more restrictive than the rest of this service, which is owner/admin/accountant/viewer. Saving and
// deleting a target (accounting.target_cost_save/target_cost_delete) only need accounting.require_manager,
// so a manager who cannot see the CEO dashboard can still maintain the targets that feed it. Node never
// widens either check: every route just calls the function and lets sendError turn a 42501 from the
// database into the normal "you don't have access to that" response, same as every other gated RPC here.
module.exports = function registerTargetCosting(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('accounting');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const rpc = async (req, name, args) => {
    const { data, error } = await schema(req).rpc(name, { p_tenant: req.tenantId, ...args });
    if (error) throw error;
    return data;
  };

  const requireId = (value, label) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${label}`);
    return value;
  };

  const optionalUuid = (value, label) => (value === undefined || value === null || value === '' ? null : requireId(value, label));

  const requireText = (value, label) => {
    if (typeof value !== 'string' || !value.trim()) throw badRequest(`${label} is required`);
    return value;
  };

  const requireNumber = (value, label) => {
    const number = Number(value);
    if (!Number.isFinite(number)) throw badRequest(`${label} must be a number`);
    return number;
  };

  const optionalText = (value) => (value === undefined || value === null || value === '' ? null : String(value));

  // accounting.target_cost_save validates the name, price, margin and the shape of each cost part itself
  // (up to 50, each {name, amount}); this only checks the body is well-formed enough to send.
  const optionalComponents = (value) => {
    if (value === undefined || value === null) return [];
    if (!Array.isArray(value)) throw badRequest('Components must be a list');
    return value;
  };

  // GET /target-costing -> accounting.target_costing: the CEO dashboard (items to pick from, plus every
  // target with its allowed/current cost, gap, status and a human "why" explanation). CEO-only.
  app.get('/target-costing', async (req, res) => {
    try {
      res.json(await rpc(req, 'target_costing', {}));
    } catch (error) {
      sendError(res, error);
    }
  });

  // POST /target-costing  body { id?, name, item_id?, target_price, target_margin_pct, components?, note? }
  // -> accounting.target_cost_save. Creates when id is absent, otherwise updates that record. Manager-only.
  app.post('/target-costing', async (req, res) => {
    try {
      const body = req.body || {};
      const id = await rpc(req, 'target_cost_save', {
        p_id: optionalUuid(body.id, 'target cost id'),
        p_name: requireText(body.name, 'Name'),
        p_item: optionalUuid(body.item_id, 'item'),
        p_target_price: requireNumber(body.target_price, 'Target price'),
        p_target_margin_pct: requireNumber(body.target_margin_pct, 'Target margin'),
        p_components: optionalComponents(body.components),
        p_note: optionalText(body.note)
      });
      res.status(body.id ? 200 : 201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  // DELETE /target-costing/:id -> accounting.target_cost_delete. Manager-only.
  app.delete('/target-costing/:id', async (req, res) => {
    try {
      await rpc(req, 'target_cost_delete', { p_id: requireId(req.params.id, 'target cost id') });
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });
};
