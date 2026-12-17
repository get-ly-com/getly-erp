// Run with: node --test cost-alloc-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  toCents,
  splitByWeights,
  buildTree,
  wouldCreateCycle,
  rollUp,
  validateRule,
  runAllocation,
} = require('./cost-alloc-calc');

const centre = (id, parentId = null, code = id) => ({ id, code, name: id.toUpperCase(), parentId });

test('toCents rounds to the nearest cent without float drift', () => {
  assert.equal(toCents(1.005), 101);
  assert.equal(toCents(0.1 + 0.2), 30);
  assert.equal(toCents(-2.675), -268);
  assert.equal(toCents('12.34'), 1234);
  assert.throws(() => toCents('abc'), /number/);
});

test('splitByWeights hands the residue cents to the largest remainders', () => {
  const parts = splitByWeights(100, [1, 1, 1]);
  assert.deepEqual(parts, [34, 33, 33]);
  assert.equal(parts.reduce((a, b) => a + b, 0), 100);
});

test('splitByWeights is deterministic on ties (first index wins) and keeps sign', () => {
  assert.deepEqual(splitByWeights(-100, [1, 1, 1]), [-34, -33, -33]);
  assert.deepEqual(splitByWeights(1, [1, 1]), [1, 0]);
  assert.deepEqual(splitByWeights(0, [3, 7]), [0, 0]);
});

test('splitByWeights rejects a zero weight total', () => {
  assert.throws(() => splitByWeights(100, [0, 0]), /zero/);
});

test('buildTree nests children under parents, sorted by code', () => {
  const roots = buildTree([centre('b', 'a'), centre('a'), centre('c', 'a')]);
  assert.equal(roots.length, 1);
  assert.equal(roots[0].id, 'a');
  assert.deepEqual(roots[0].children.map((n) => n.id), ['b', 'c']);
});

test('buildTree handles a single node', () => {
  const roots = buildTree([centre('solo')]);
  assert.equal(roots.length, 1);
  assert.deepEqual(roots[0].children, []);
});

test('buildTree rejects a cycle', () => {
  assert.throws(() => buildTree([centre('a', 'c'), centre('b', 'a'), centre('c', 'b')]), /cycle/i);
  assert.throws(() => buildTree([centre('a', 'a')]), /cycle|own parent/i);
});

test('buildTree rejects an unknown parent', () => {
  assert.throws(() => buildTree([centre('a', 'ghost')]), /parent/i);
});

test('wouldCreateCycle spots a move under a descendant', () => {
  const list = [centre('a'), centre('b', 'a'), centre('c', 'b')];
  assert.equal(wouldCreateCycle(list, 'a', 'c'), true);
  assert.equal(wouldCreateCycle(list, 'a', 'a'), true);
  assert.equal(wouldCreateCycle(list, 'c', 'a'), false);
  assert.equal(wouldCreateCycle(list, 'b', null), false);
});

test('rollUp sums leaf costs into every ancestor to the cent', () => {
  const list = [centre('hq'), centre('ops', 'hq'), centre('wh', 'ops'), centre('it', 'hq')];
  const { tree, total } = rollUp(list, { ops: 10.1, wh: 0.2, it: 5 });
  const [hq] = tree;
  assert.equal(hq.own, 0);
  assert.equal(hq.total, 15.3);
  const ops = hq.children.find((n) => n.id === 'ops');
  assert.equal(ops.own, 10.1);
  assert.equal(ops.total, 10.3);
  assert.equal(total, 15.3);
});

test('rollUp of a single node with no cost is zero', () => {
  const { tree, total } = rollUp([centre('solo')], {});
  assert.equal(tree[0].total, 0);
  assert.equal(total, 0);
});

test('validateRule accepts percentages that sum to 100', () => {
  const rule = validateRule({
    sourceId: 's', method: 'percent',
    targets: [{ targetId: 'a', percent: 33.3333 }, { targetId: 'b', percent: 33.3333 }, { targetId: 'c', percent: 33.3334 }],
  });
  assert.equal(rule.targets.length, 3);
});

test('validateRule rejects percentages that do not sum to 100', () => {
  assert.throws(() => validateRule({
    sourceId: 's', method: 'percent', targets: [{ targetId: 'a', percent: 60 }, { targetId: 'b', percent: 30 }],
  }), /100/);
});

test('validateRule rejects a zero driver total, self targets and duplicates', () => {
  assert.throws(() => validateRule({
    sourceId: 's', method: 'driver', driverName: 'headcount', targets: [{ targetId: 'a', driverValue: 0 }, { targetId: 'b', driverValue: 0 }],
  }), /zero/);
  assert.throws(() => validateRule({ sourceId: 's', method: 'percent', targets: [{ targetId: 's', percent: 100 }] }), /itself/);
  assert.throws(() => validateRule({
    sourceId: 's', method: 'percent', targets: [{ targetId: 'a', percent: 50 }, { targetId: 'a', percent: 50 }],
  }), /twice/);
  assert.throws(() => validateRule({ sourceId: 's', method: 'magic', targets: [] }), /method/i);
});

test('runAllocation splits by percent with the residue reconciled to the cent', () => {
  const result = runAllocation({
    costs: { s: 100, a: 0, b: 0, c: 0 },
    rules: [{ id: 'r1', sequence: 1, sourceId: 's', method: 'percent', targets: [
      { targetId: 'a', percent: 33.3333 }, { targetId: 'b', percent: 33.3333 }, { targetId: 'c', percent: 33.3334 },
    ] }],
  });
  const lines = result.steps[0].lines;
  assert.deepEqual(lines.map((l) => l.amount), [33.33, 33.33, 33.34]);
  assert.equal(result.reconciled, true);
  const s = result.table.find((row) => row.centreId === 's');
  assert.equal(s.final, 0);
  assert.equal(s.allocatedOut, 100);
});

test('runAllocation splits by a driver (square metres)', () => {
  const result = runAllocation({
    costs: { rent: 1000, shop: 0, office: 0 },
    rules: [{ id: 'r', sequence: 1, sourceId: 'rent', method: 'driver', driverName: 'sqm', targets: [
      { targetId: 'shop', driverValue: 300 }, { targetId: 'office', driverValue: 100 },
    ] }],
  });
  assert.deepEqual(result.steps[0].lines.map((l) => l.amount), [750, 250]);
  assert.equal(result.totalCost, 1000);
});

test('runAllocation step-down: earlier service centres never receive back', () => {
  // IT serves HR and the two production lines; HR serves IT (ignored, IT closed) and production.
  const result = runAllocation({
    costs: { it: 900, hr: 300, p1: 1000, p2: 2000 },
    rules: [
      { id: 'hrRule', sequence: 2, sourceId: 'hr', method: 'percent', targets: [
        { targetId: 'it', percent: 50 }, { targetId: 'p1', percent: 25 }, { targetId: 'p2', percent: 25 },
      ] },
      { id: 'itRule', sequence: 1, sourceId: 'it', method: 'driver', driverName: 'headcount', targets: [
        { targetId: 'hr', driverValue: 1 }, { targetId: 'p1', driverValue: 1 }, { targetId: 'p2', driverValue: 1 },
      ] },
    ],
  });
  assert.deepEqual(result.steps.map((s) => s.ruleId), ['itRule', 'hrRule']);
  // IT 900 -> 300 each. HR now 600; IT is closed so HR splits 25:25 -> 300/300.
  const hrStep = result.steps[1];
  assert.equal(hrStep.amount, 600);
  assert.deepEqual(hrStep.excludedTargets, ['it']);
  assert.deepEqual(hrStep.lines.map((l) => [l.targetId, l.amount]), [['p1', 300], ['p2', 300]]);
  const byId = Object.fromEntries(result.table.map((row) => [row.centreId, row]));
  assert.equal(byId.it.final, 0);
  assert.equal(byId.hr.received, 300);
  assert.equal(byId.hr.final, 0);
  assert.equal(byId.p1.final, 1600);
  assert.equal(byId.p2.final, 2600);
  assert.equal(result.reconciled, true);
  assert.equal(result.totalCost, 4200);
});

test('runAllocation ties on sequence break by rule id, so order is deterministic', () => {
  const rules = [
    { id: 'b', sequence: 1, sourceId: 'y', method: 'percent', targets: [{ targetId: 'z', percent: 100 }] },
    { id: 'a', sequence: 1, sourceId: 'x', method: 'percent', targets: [{ targetId: 'z', percent: 100 }] },
  ];
  const result = runAllocation({ costs: { x: 1, y: 2, z: 0 }, rules });
  assert.deepEqual(result.steps.map((s) => s.ruleId), ['a', 'b']);
});

test('runAllocation rejects two rules for the same source and a step with no open targets', () => {
  const dup = [
    { id: 'a', sequence: 1, sourceId: 'x', method: 'percent', targets: [{ targetId: 'z', percent: 100 }] },
    { id: 'b', sequence: 2, sourceId: 'x', method: 'percent', targets: [{ targetId: 'y', percent: 100 }] },
  ];
  assert.throws(() => runAllocation({ costs: { x: 1 }, rules: dup }), /more than one rule/);
  const closed = [
    { id: 'a', sequence: 1, sourceId: 'x', method: 'percent', targets: [{ targetId: 'y', percent: 100 }] },
    { id: 'b', sequence: 2, sourceId: 'y', method: 'percent', targets: [{ targetId: 'x', percent: 100 }] },
  ];
  assert.throws(() => runAllocation({ costs: { x: 1, y: 1 }, rules: closed }), /no target left/);
});

test('runAllocation with a zero source balance gives zero lines and still reconciles', () => {
  const result = runAllocation({
    costs: { a: 50 },
    rules: [{ id: 'r', sequence: 1, sourceId: 's', method: 'percent', targets: [{ targetId: 'a', percent: 100 }] }],
  });
  assert.equal(result.steps[0].amount, 0);
  assert.equal(result.steps[0].lines[0].amount, 0);
  assert.equal(result.reconciled, true);
  assert.equal(result.totalCost, 50);
});

test('runAllocation awkward pennies: 0.01 over three targets never loses a cent', () => {
  const result = runAllocation({
    costs: { s: 0.01 },
    rules: [{ id: 'r', sequence: 1, sourceId: 's', method: 'driver', driverName: 'revenue', targets: [
      { targetId: 'a', driverValue: 1 }, { targetId: 'b', driverValue: 1 }, { targetId: 'c', driverValue: 1 },
    ] }],
  });
  const sum = result.steps[0].lines.reduce((acc, l) => acc + toCents(l.amount), 0);
  assert.equal(sum, 1);
  assert.equal(result.reconciled, true);
});
