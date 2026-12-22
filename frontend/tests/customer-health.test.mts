import test from 'node:test';
import assert from 'node:assert/strict';
import { joinWords, measuredLine, pointsLine, trendLine } from '@/lib/customerHealth';

test('health trend never invents a change', () => {
  assert.equal(trendLine(72, 60), 'Up 12 points on 30 days ago');
  assert.equal(trendLine(59, 60), 'Down 1 point on 30 days ago');
  assert.equal(trendLine(60, 60), 'Same as 30 days ago');
  assert.equal(trendLine(60, null), 'No score 30 days ago');
  assert.equal(trendLine(null, 40), 'No score yet');
});

test('factor points are shown in the rule weight, or not measured', () => {
  assert.equal(pointsLine({ points: 0.5, weight: 20 }), '10 of 20');
  assert.equal(pointsLine({ points: 1, weight: 15 }), '15 of 15');
  assert.equal(pointsLine({ points: null, weight: 15 }), 'Not measured');
});

test('the score says which rules were left out', () => {
  const f = (label: string, points: number | null) => ({ factor: label, label, weight: 10, points, value: null, reason: '' });
  assert.equal(measuredLine({ band: 'healthy', measured_weight: 75, factors: [f('Sign-ins', 1), f('Failed payments', null), f('Open support requests', null)] }),
    'Scored on 75 of 100 weight; not measured yet: failed payments and open support requests.');
  assert.equal(measuredLine({ band: 'watch', measured_weight: 100, factors: [f('Sign-ins', 0.5)] }), 'Every rule was measured.');
  assert.match(measuredLine({ band: 'not_enough_history', measured_weight: 0, factors: [] }), /Under 30 days/);
  assert.equal(joinWords(['a', 'b', 'c']), 'a, b and c');
});
