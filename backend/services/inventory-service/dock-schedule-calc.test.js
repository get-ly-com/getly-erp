const test = require('node:test');
const assert = require('node:assert/strict');
const { scheduleDocks } = require('./dock-schedule-calc');

const doors = [
  { id: 'D1', types: ['dry', 'reefer'] },
  { id: 'D2', types: ['dry'] }
];

test('places a booking on the first compatible free door', () => {
  const plan = scheduleDocks(doors, [
    { id: 'B1', start: '2026-12-16T08:00', end: '2026-12-16T09:00', trailer_type: 'dry' }
  ]);

  assert.deepEqual(plan.placements, [
    { booking_id: 'B1', door_id: 'D1', start: '2026-12-16T08:00', end: '2026-12-16T09:00' }
  ]);
  assert.deepEqual(plan.unplaced, []);
});

test('never places two bookings on one door at overlapping times', () => {
  const plan = scheduleDocks(doors, [
    { id: 'B1', start: '2026-12-16T08:00', end: '2026-12-16T10:00', trailer_type: 'dry' },
    { id: 'B2', start: '2026-12-16T09:00', end: '2026-12-16T11:00', trailer_type: 'dry' }
  ]);

  assert.deepEqual(plan.placements.map((p) => [p.booking_id, p.door_id]), [['B1', 'D1'], ['B2', 'D2']]);
});

test('back-to-back bookings can share a door (end time is exclusive)', () => {
  const plan = scheduleDocks([{ id: 'D1', types: ['dry'] }], [
    { id: 'B1', start: '2026-12-16T08:00', end: '2026-12-16T09:00', trailer_type: 'dry' },
    { id: 'B2', start: '2026-12-16T09:00', end: '2026-12-16T10:00', trailer_type: 'dry' }
  ]);

  assert.deepEqual(plan.placements.map((p) => p.door_id), ['D1', 'D1']);
  assert.deepEqual(plan.unplaced, []);
});

test('honours a door preference when that door is compatible and free', () => {
  const plan = scheduleDocks(doors, [
    { id: 'B1', start: '2026-12-16T08:00', end: '2026-12-16T09:00', trailer_type: 'dry', door_preference: 'D2' }
  ]);

  assert.equal(plan.placements[0].door_id, 'D2');
});

test('falls back from a preferred door that is busy or incompatible', () => {
  const plan = scheduleDocks(doors, [
    { id: 'B1', start: '2026-12-16T08:00', end: '2026-12-16T09:00', trailer_type: 'reefer', door_preference: 'D2' },
    { id: 'B2', start: '2026-12-16T08:30', end: '2026-12-16T09:30', trailer_type: 'dry', door_preference: 'D1' }
  ]);

  assert.deepEqual(plan.placements.map((p) => [p.booking_id, p.door_id]), [['B1', 'D1'], ['B2', 'D2']]);
});

test('reports a booking with no compatible door and no nearest conflict', () => {
  const plan = scheduleDocks(doors, [
    { id: 'B1', start: '2026-12-16T08:00', end: '2026-12-16T09:00', trailer_type: 'tanker' }
  ]);

  assert.deepEqual(plan.placements, []);
  assert.deepEqual(plan.unplaced, [
    { booking_id: 'B1', reason: 'no_compatible_door', nearest_conflict: null }
  ]);
});

test('reports an unplaced booking with the nearest overlapping conflict', () => {
  const single = [{ id: 'D1', types: ['dry'] }];
  const plan = scheduleDocks(single, [
    { id: 'B1', start: '2026-12-16T08:00', end: '2026-12-16T10:00', trailer_type: 'dry' },
    { id: 'B2', start: '2026-12-16T09:30', end: '2026-12-16T11:00', trailer_type: 'dry' }
  ]);

  assert.deepEqual(plan.placements.map((p) => p.booking_id), ['B1']);
  assert.deepEqual(plan.unplaced, [
    {
      booking_id: 'B2',
      reason: 'all_doors_busy',
      nearest_conflict: { booking_id: 'B1', door_id: 'D1', start: '2026-12-16T08:00', end: '2026-12-16T10:00' }
    }
  ]);
});

test('does not mutate the inputs', () => {
  const bookings = [{ id: 'B1', start: '2026-12-16T08:00', end: '2026-12-16T09:00', trailer_type: 'dry' }];
  const snapshot = JSON.stringify({ doors, bookings });

  scheduleDocks(doors, bookings);

  assert.equal(JSON.stringify({ doors, bookings }), snapshot);
});

test('rejects a booking that ends before it starts or has an unreadable time', () => {
  assert.throws(
    () => scheduleDocks(doors, [{ id: 'B1', start: '2026-12-16T10:00', end: '2026-12-16T09:00', trailer_type: 'dry' }]),
    TypeError
  );
  assert.throws(
    () => scheduleDocks(doors, [{ id: 'B1', start: 'not a time', end: '2026-12-16T09:00', trailer_type: 'dry' }]),
    TypeError
  );
});
