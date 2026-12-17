// Freight bill audit (Shipping & Logistics gap register item #23, MEDIUM priority).
//
// Audit scope: inventory.tms_rate_cards and the TMS pricing rules (normaliseRateCard,
// chargeableWeight, priceCard from ./tms-calc) already compute what a carrier SHOULD charge
// for a shipment (see tms.js /tms/rate-shop). What was missing was comparing that expected
// charge against what the carrier actually billed, and flagging the difference. This file adds
// that comparison only -- no AI/ML, pure deterministic arithmetic, no new tables or database
// functions. The route layer (./freight-audit.js) is stateless: it takes a rate card (read from
// inventory.tms_rate_cards, already live and RLS-protected) plus the shipment and the billed
// amount, and returns the variance. Nothing is persisted; callers that want a record of the
// audit result can store the response alongside their own invoice/bill record.

const { normaliseRateCard, chargeableWeight, priceCard } = require('./tms-calc');

const DEFAULT_TOLERANCE_PCT = 2; // flag anything billed more than 2% over the expected fare

class FreightAuditError extends Error {
  constructor(message) {
    super(message);
    this.status = 400;
  }
}

const round = (value, places = 2) => {
  const factor = 10 ** places;
  return Math.round((value + Number.EPSILON) * factor) / factor;
};

const positiveAmount = (value, label) => {
  const n = Number(value);
  if (!Number.isFinite(n) || n < 0) throw new FreightAuditError(`${label} must be a number of 0 or more`);
  return n;
};

// Computes the expected freight charge for a shipment against one rate card, using the same
// rules as rate shopping, then compares it with what the carrier actually billed.
function auditFreightBill(rawCard, shipment, billedAmount, toleranceePct = DEFAULT_TOLERANCE_PCT) {
  let card;
  try {
    card = normaliseRateCard(rawCard);
  } catch (error) {
    throw new FreightAuditError(error.message);
  }

  const tolerance = Number(toleranceePct);
  if (!Number.isFinite(tolerance) || tolerance < 0) throw new FreightAuditError('Tolerance must be a number of 0 or more');

  const billed = positiveAmount(billedAmount, 'The billed amount');

  let weight;
  let quote;
  try {
    weight = chargeableWeight(shipment, card.volumetric_divisor);
    quote = priceCard(card, { zone: shipment?.zone ?? null, distance_km: shipment?.distance_km ?? null, chargeable_kg: weight.chargeable_kg });
  } catch (error) {
    throw new FreightAuditError(error.message);
  }

  if (!quote) {
    return {
      rate_card_id: card.id,
      carrier: card.carrier,
      service: card.service,
      chargeable_kg: weight.chargeable_kg,
      expected: null,
      billed,
      variance: null,
      variance_pct: null,
      flagged: true,
      reason: 'no_rate_for_lane_or_weight'
    };
  }

  const variance = round(billed - quote.total);
  const variancePct = quote.total > 0 ? round((variance / quote.total) * 100) : (billed > 0 ? 100 : 0);
  const flagged = Math.abs(variancePct) > tolerance;

  return {
    rate_card_id: card.id,
    carrier: card.carrier,
    service: card.service,
    chargeable_kg: weight.chargeable_kg,
    expected: quote.total,
    billed,
    variance,
    variance_pct: variancePct,
    flagged,
    reason: flagged ? (variance > 0 ? 'overbilled' : 'underbilled') : null
  };
}

// Audits a whole batch of bills against their matching rate cards (by rate_card_id) in one pass,
// and returns only those that are flagged first, sorted by the largest overbill.
function auditFreightBatch(cardsById, bills, toleranceePct = DEFAULT_TOLERANCE_PCT) {
  if (!cardsById || typeof cardsById !== 'object') throw new FreightAuditError('Rate cards must be a map of id to card');
  if (!Array.isArray(bills)) throw new FreightAuditError('Bills must be a list');

  const results = bills.map((bill, index) => {
    const card = cardsById[bill?.rate_card_id];
    if (!card) {
      return {
        bill_index: index,
        rate_card_id: bill?.rate_card_id ?? null,
        expected: null,
        billed: bill?.billed_amount ?? null,
        variance: null,
        variance_pct: null,
        flagged: true,
        reason: 'unknown_rate_card'
      };
    }
    return { bill_index: index, ...auditFreightBill(card, bill.shipment, bill.billed_amount, toleranceePct) };
  });

  const flaggedFirst = [...results].sort((a, b) => {
    if (a.flagged !== b.flagged) return a.flagged ? -1 : 1;
    return (b.variance ?? 0) - (a.variance ?? 0);
  });

  return {
    results,
    flagged: flaggedFirst.filter((row) => row.flagged),
    total_flagged: results.filter((row) => row.flagged).length,
    total_overbilled: round(results.reduce((sum, row) => sum + (row.flagged && row.variance > 0 ? row.variance : 0), 0))
  };
}

module.exports = {
  FreightAuditError,
  DEFAULT_TOLERANCE_PCT,
  auditFreightBill,
  auditFreightBatch
};
