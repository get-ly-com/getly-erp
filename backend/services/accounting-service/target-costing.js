// Target costing: given a target selling price and margin %, back into the maximum allowable
// cost for a product, then compare it with what the product actually costs today.
// The maths lives in ./target-costing-calc.js; this file validates input, finds the actual cost
// (reusing the bill-of-materials rollup in mfg.bom_cost() when the item is made from one, or the
// item's own stock cost otherwise) and saves the comparison.
const { backIntoTargetCost, costGap } = require('./target-costing-calc');

const MAX_NOTES = 1000;

module.exports = function registerTargetCosting(app, { sendError, UUID }) {
  const accounting = (req) => req.db.schema('accounting');
  const inventory = (req) => req.db.schema('inventory');
  const mfg = (req) => req.db.schema('mfg');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  const parseId = (value, label) => {
    if (!UUID.test(String(value || ''))) throw badRequest(`Invalid ${label}`);
    return value;
  };

  const loadItem = async (req, itemId) => {
    const { data, error } = await inventory(req).from('items')
      .select('id, sku, name, avg_cost')
      .eq('tenant_id', req.tenantId).eq('id', itemId).maybeSingle();
    if (error) throw error;
    if (!data) throw notFound('Item not found');
    return data;
  };

  // The item's cost today: an active bill of materials rolled up if it has one, else its stock cost.
  const loadActualCost = async (req, item) => {
    const { data: bom, error: bomError } = await mfg(req).from('boms')
      .select('id').eq('tenant_id', req.tenantId).eq('item_id', item.id).eq('active', true).maybeSingle();
    if (bomError) throw bomError;
    if (!bom) return { actualCost: Number(item.avg_cost) || 0, costSource: 'stock' };

    const { data: rolled, error: rollError } = await mfg(req).rpc('bom_cost', { p_bom: bom.id, p_depth: 0 });
    if (rollError) throw rollError;
    if (!rolled) return { actualCost: Number(item.avg_cost) || 0, costSource: 'stock' };
    return { actualCost: Number(rolled.unit_cost) || 0, costSource: 'bom' };
  };

  const toRow = (row) => ({
    id: row.id,
    item_id: row.item_id,
    item_sku: row.item_sku ?? undefined,
    item_name: row.item_name ?? undefined,
    target_price: Number(row.target_price),
    target_margin_pct: Number(row.target_margin_pct),
    target_cost: Number(row.target_cost),
    actual_cost: Number(row.actual_cost),
    cost_source: row.cost_source,
    cost_gap: Number(row.cost_gap),
    cost_gap_pct: row.cost_gap_pct === null ? null : Number(row.cost_gap_pct),
    gap_status: row.gap_status,
    notes: row.notes,
    created_at: row.created_at,
    updated_at: row.updated_at
  });

  // Price/margin -> target cost only, with no item and nothing saved. Lets the UI show the number as it is typed.
  app.post('/target-costing/calculate', (req, res) => {
    try {
      const body = req.body || {};
      const result = backIntoTargetCost({ targetPrice: body.target_price, targetMarginPct: body.target_margin_pct });
      res.json({ target_price: result.targetPrice, target_margin_pct: result.targetMarginPct, target_cost: result.targetCost });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/target-costing', async (req, res) => {
    try {
      const { data, error } = await accounting(req).from('target_costs')
        .select('*, inventory.items!inner(sku, name)')
        .eq('tenant_id', req.tenantId)
        .order('updated_at', { ascending: false });
      if (error) throw error;
      res.json((data || []).map((row) => toRow({
        ...row, item_sku: row.items?.sku, item_name: row.items?.name
      })));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/target-costing/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'target cost id');
      const { data, error } = await accounting(req).from('target_costs')
        .select('*').eq('tenant_id', req.tenantId).eq('id', id).maybeSingle();
      if (error) throw error;
      if (!data) throw notFound('Target cost not found');
      res.json(toRow(data));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Body: item_id, target_price, target_margin_pct, notes (optional). One record per item: saving
  // again for the same item recalculates the actual cost and replaces the earlier comparison.
  app.post('/target-costing', async (req, res) => {
    try {
      const body = req.body || {};
      const itemId = parseId(body.item_id, 'item id');
      const item = await loadItem(req, itemId);
      const target = backIntoTargetCost({ targetPrice: body.target_price, targetMarginPct: body.target_margin_pct });
      const { actualCost, costSource } = await loadActualCost(req, item);
      const gap = costGap({ targetCost: target.targetCost, actualCost });
      const notes = typeof body.notes === 'string' ? body.notes.trim().slice(0, MAX_NOTES) || null : null;

      const row = {
        tenant_id: req.tenantId,
        item_id: itemId,
        target_price: target.targetPrice,
        target_margin_pct: target.targetMarginPct,
        target_cost: target.targetCost,
        actual_cost: gap.actualCost,
        cost_source: costSource,
        cost_gap: gap.gap,
        cost_gap_pct: gap.gapPct,
        gap_status: gap.status,
        notes,
        updated_at: new Date().toISOString()
      };

      const { data, error } = await accounting(req).from('target_costs')
        .upsert(row, { onConflict: 'tenant_id,item_id' })
        .select('*');
      if (error) throw error;
      res.status(201).json(toRow({ ...data[0], item_sku: item.sku, item_name: item.name }));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/target-costing/:id', async (req, res) => {
    try {
      const id = parseId(req.params.id, 'target cost id');
      const { data, error } = await accounting(req).from('target_costs')
        .delete().eq('id', id).eq('tenant_id', req.tenantId).select('id');
      if (error) throw error;
      if (!data.length) throw notFound('Target cost not found');
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });
};
