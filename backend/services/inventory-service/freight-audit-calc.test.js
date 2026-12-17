const test = require('node:test');
const assert = require('node:assert/strict');
const { FreightAuditError, auditFreightBill, auditFreightBatch } = require('./freight-audit-calc');

const card = () => ({
  id: 'card-1',
  carrier: 'Acme Freight',
  service: 'Standard',
  zones: ['Zone A'],
  distance_bands: [],
  weight_breaks: [{ max_kg: 1000, per_kg: 2 }],
  base_fee: 10,
  min_charge: 0,
  fuel_surcharge_pct: 10,
  transit_days: 2,
  volumetric_divisor: 5000
});

const shipment = () => ({ zone: 'Zone A', weight_kg: 20, ship_date: '2026-12-01' });

test('matches billed amount within tolerance: not flagged', () => {
  // Arrange: expected = (10 + 0 + 20*2) * 1.10 = 55
  const result = auditFreightBill(card(), shipment(), 55);
  // Act / Assert
  assert.equal(result.expected, 55);
  assert.equal(result.billed, 55);
  assert.equal(result.variance, 0);
  assert.equal(result.flagged, false);
  assert.equal(result.reason, null);
});

test('flags an overbilled amount beyond the default tolerance', () => {
  // Arrange
  const result = auditFreightBill(card(), shipment(), 70);
  // Assert
  assert.equal(result.flagged, true);
  assert.equal(result.reason, 'overbilled');
  assert.ok(result.variance > 0);
});

test('flags an underbilled amount beyond the default tolerance', () => {
  // Arrange
  const result = auditFreightBill(card(), shipment(), 30);
  // Assert
  assert.equal(result.flagged, true);
  assert.equal(result.reason, 'underbilled');
  assert.ok(result.variance < 0);
});

test('stays within a wider tolerance band when given one', () => {
  // Arrange: 55 expected, billed 56 is ~1.8% over -- within a 5% tolerance
  const result = auditFreightBill(card(), shipment(), 56, 5);
  // Assert
  assert.equal(result.flagged, false);
});

test('flags a shipment that no weight break on the card can carry', () => {
  // Arrange
  const narrowCard = { ...card(), weight_breaks: [{ max_kg: 5, per_kg: 2 }] };
  const result = auditFreightBill(narrowCard, shipment(), 55);
  // Assert
  assert.equal(result.expected, null);
  assert.equal(result.flagged, true);
  assert.equal(result.reason, 'no_rate_for_lane_or_weight');
});

test('rejects a negative billed amount', () => {
  // Act / Assert
  assert.throws(() => auditFreightBill(card(), shipment(), -5), FreightAuditError);
});

test('rejects an invalid rate card', () => {
  // Act / Assert
  assert.throws(() => auditFreightBill({ ...card(), weight_breaks: [] }, shipment(), 55), FreightAuditError);
});

test('batch audit flags unknown rate cards and sorts flagged bills first by overbill size', () => {
  // Arrange
  const cardsById = { 'card-1': card() };
  const bills = [
    { rate_card_id: 'card-1', shipment: shipment(), billed_amount: 55 }, // not flagged
    { rate_card_id: 'card-1', shipment: shipment(), billed_amount: 90 }, // flagged, big overbill
    { rate_card_id: 'missing', shipment: shipment(), billed_amount: 20 } // unknown card
  ];
  // Act
  const result = auditFreightBatch(cardsById, bills);
  // Assert
  assert.equal(result.total_flagged, 2);
  assert.equal(result.flagged[0].bill_index, 1);
  assert.equal(result.flagged[1].reason, 'unknown_rate_card');
  assert.ok(result.total_overbilled > 0);
});

test('batch audit rejects a non-array bills argument', () => {
  // Act / Assert
  assert.throws(() => auditFreightBatch({}, 'nope'), FreightAuditError);
});
