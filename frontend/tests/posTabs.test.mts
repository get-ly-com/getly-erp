import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  canRecall, courseOptions, heldCourses, mergeTargets, moveTargets, newItemIds, RECALL_WINDOW_MS, seatOptions, sendableNow,
} from '../lib/posTabs.ts';

const areas = [
  { id: 'a1', name: 'Inside', tables: [
    { id: 't1', name: '1', status: 'free', active: true },
    { id: 't2', name: '2', status: 'open', active: true, tab_id: 'tab-2' },
    { id: 't3', name: '3', status: 'free', active: false },
  ] },
  { id: 'a2', name: 'Patio', tables: [{ id: 't4', name: '4', status: 'bill', active: true, tab_id: 'tab-4' }] },
];

test('move targets are free, active tables only', () => {
  assert.deepEqual(moveTargets(areas), [{ id: 't1', name: '1' }]);
});

test('merge targets exclude the current bill and closed bills', () => {
  const others = [
    { id: 'tab-5', label: 'Sara', status: 'open' },
    { id: 'tab-6', label: 'Old', status: 'closed' },
    { id: 'tab-self', label: 'Me', status: 'open' },
  ];
  assert.deepEqual(mergeTargets(areas, others, 'tab-self'), [
    { id: 'tab-2', label: '2' },
    { id: 'tab-4', label: '4' },
    { id: 'tab-5', label: 'Sara' },
  ]);
});

test('held courses are the unsent courses after the first, lowest first', () => {
  const items = [
    { id: 'a', kitchen_status: 'pending', course: 3 },
    { id: 'b', kitchen_status: 'pending', course: 2 },
    { id: 'c', kitchen_status: 'pending', course: 3 },
    { id: 'd', kitchen_status: 'new', course: 2 },
    { id: 'e', kitchen_status: 'pending', course: 1 },
  ];
  assert.deepEqual(heldCourses(items), [2, 3]);
});

test('send to kitchen counts course 1 dishes that are still pending', () => {
  const items = [
    { id: 'a', kitchen_status: 'pending', course: 1 },
    { id: 'b', kitchen_status: 'pending', course: 2 },
    { id: 'c', kitchen_status: 'pending', course: 1, order_id: 'o1' },
  ];
  assert.equal(sendableNow(items), 1);
});

test('course and seat options cover the database limits', () => {
  assert.deepEqual(courseOptions(), [1, 2, 3, 4, 5, 6, 7, 8, 9]);
  assert.equal(seatOptions().length, 20);
  assert.equal(seatOptions()[19], 20);
});

test('sound fires only for items that were not new last time', () => {
  const previous = new Set(['x']);
  const tickets = [{ items: [{ id: 'x', status: 'new' }, { id: 'y', status: 'new' }, { id: 'z', status: 'cooking' }] }];
  assert.deepEqual(newItemIds(previous, tickets), ['y']);
});

test('a kitchen step can be recalled for 10 minutes only', () => {
  const made = Date.parse('2026-12-18T12:00:00Z');
  assert.equal(canRecall(new Date(made).toISOString(), made + 1000), true);
  assert.equal(canRecall(new Date(made).toISOString(), made + RECALL_WINDOW_MS - 1), true);
  assert.equal(canRecall(new Date(made).toISOString(), made + RECALL_WINDOW_MS), false);
  assert.equal(canRecall(null, made), false);
  assert.equal(canRecall('not a date', made), false);
});
