// ATP and split shipment endpoints. The rules are in ./atp-calc.js; this file reads the request,
// saves each promise to inventory.atp_promises (migration 6160) and sends the answer back.
// "Today" is always the server's date, so a promise cannot be backdated.
const { promiseQuantity, planSplitShipments } = require('./atp-calc');

const MAX_ROWS = 5000;

const userError = (message) => Object.assign(new Error(message), { status: 400 });

const todayUtc = () => new Date().toISOString().slice(0, 10);

const rowsOf = (rows, label, UUID) => {
  if (rows == null) return [];
  if (!Array.isArray(rows)) throw userError(`${label} must be a list`);
  if (rows.length > MAX_ROWS) throw userError(`Send at most ${MAX_ROWS} ${label.toLowerCase()} at a time`);
  if (UUID && rows.some((row) => !UUID.test(row?.item_id || ''))) throw userError('Each row needs a valid item');
  return rows;
};

module.exports = function register(app, { sendError, UUID }) {
  // Can this item's quantity be promised, and on which date? Saves the answer.
  app.post('/atp/promise', async (req, res) => {
    try {
      const body = req.body || {};
      if (!UUID.test(body.item_id || '')) throw userError('Choose an item');
      const today = todayUtc();
      const inputs = {
        today,
        on_hand: body.on_hand,
        receipts: rowsOf(body.receipts, 'Receipts', null),
        commitments: rowsOf(body.commitments, 'Commitments', null)
      };
      const result = promiseQuantity({
        today,
        onHand: inputs.on_hand,
        receipts: inputs.receipts,
        commitments: inputs.commitments,
        quantity: body.quantity
      });

      const { data, error } = await req.db.schema('inventory')
        .from('atp_promises')
        .insert({
          tenant_id: req.tenantId,
          item_id: body.item_id,
          requested_qty: result.requested_qty,
          promised_qty: result.promised_qty,
          promised_date: result.promised_date,
          status: result.status,
          inputs
        })
        .select('id')
        .single();
      if (error) throw error;

      res.status(201).json({ ...result, id: data.id, item_id: body.item_id });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Split an order into parts, each with the date its stock is available. Nothing is saved.
  app.post('/atp/split', (req, res) => {
    try {
      const body = req.body || {};
      const plan = planSplitShipments({
        today: todayUtc(),
        onHand: body.on_hand,
        receipts: rowsOf(body.receipts, 'Receipts', UUID),
        commitments: rowsOf(body.commitments, 'Commitments', UUID),
        lines: rowsOf(body.lines, 'Lines', UUID)
      });
      res.json(plan);
    } catch (error) {
      sendError(res, error);
    }
  });
};
