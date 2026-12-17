// Freight bill audit endpoints (Shipping & Logistics gap register item #23, MEDIUM priority).
// Reads existing, live inventory.tms_rate_cards (migration 6240 -- see tms.js) and reuses the
// same rate-card pricing rules rate shopping already uses; the only new logic is comparing the
// computed expected charge with what a carrier actually billed (see ./freight-audit-calc.js).
// Nothing is written to the database: this is a stateless audit endpoint, same spirit as
// /tms/rate-shop. RLS roles for this tenant: owner, admin, accountant, viewer (read-only here,
// so every role that can read tms_rate_cards can run an audit).
const { auditFreightBill, auditFreightBatch } = require('./freight-audit-calc');
const { sendPlanError } = require('./warehouse-route-errors');

const MAX_BATCH_BILLS = 200;
const RATE_CARD_COLUMNS = 'id, carrier, service, zones, distance_bands, weight_breaks, base_fee, min_charge, '
  + 'fuel_surcharge_pct, transit_days, volumetric_divisor, currency, is_active';

const userError = (message) => Object.assign(new Error(message), { status: 400 });

module.exports = function register(app, { sendError, UUID }) {
  const fail = (res, error) => sendPlanError(res, sendError, error);
  const rateCards = (req) => req.db.schema('inventory').from('tms_rate_cards');

  // Audit one bill against one rate card. Nothing is saved.
  app.post('/tms/freight-audit', async (req, res) => {
    try {
      const body = req.body || {};
      if (!UUID.test(body.rate_card_id || '')) throw userError('Choose a rate card');
      const { data: card, error } = await rateCards(req).select(RATE_CARD_COLUMNS)
        .eq('tenant_id', req.tenantId).eq('id', body.rate_card_id).maybeSingle();
      if (error) throw error;
      if (!card) throw Object.assign(new Error('Rate card not found'), { status: 404 });

      res.json(auditFreightBill(card, body.shipment, body.billed_amount, body.tolerance_pct));
    } catch (error) {
      fail(res, error);
    }
  });

  // Audit many bills at once, each naming its own rate_card_id, in one request. Nothing is saved;
  // callers that want a paper trail store the response next to their own invoice/bill record.
  app.post('/tms/freight-audit/batch', async (req, res) => {
    try {
      const bills = req.body?.bills;
      if (!Array.isArray(bills) || !bills.length || bills.length > MAX_BATCH_BILLS) {
        throw userError(`Send between 1 and ${MAX_BATCH_BILLS} bills`);
      }
      const ids = [...new Set(bills.map((bill) => bill?.rate_card_id).filter(Boolean))];
      if (ids.some((id) => !UUID.test(id))) throw userError('Every bill needs a valid rate_card_id');

      const { data, error } = await rateCards(req).select(RATE_CARD_COLUMNS)
        .eq('tenant_id', req.tenantId).in('id', ids);
      if (error) throw error;
      const cardsById = Object.fromEntries((data || []).map((card) => [card.id, card]));

      res.json(auditFreightBatch(cardsById, bills, req.body.tolerance_pct));
    } catch (error) {
      fail(res, error);
    }
  });
};
