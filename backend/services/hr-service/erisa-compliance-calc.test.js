const test = require('node:test');
const assert = require('node:assert/strict');
const { rankOverdue, NOTICE_LABELS } = require('./erisa-compliance-calc');

test('rankOverdue sorts most-overdue-first and labels each notice type', () => {
  const rows = [
    { notice_type: 'spd', employee_name: 'Amy', due_date: '2026-12-01' },
    { notice_type: 'cobra', employee_name: 'Zed', due_date: '2026-11-20' },
  ];
  const ranked = rankOverdue(rows, '2026-12-17');
  assert.deepEqual(ranked.map((r) => r.employee_name), ['Zed', 'Amy']);
  assert.equal(ranked[0].days_overdue, 27);
  assert.equal(ranked[1].days_overdue, 16);
  assert.equal(ranked[0].notice_label, NOTICE_LABELS.cobra);
  assert.equal(ranked[1].notice_label, NOTICE_LABELS.spd);
});

test('rankOverdue breaks ties by employee name', () => {
  const rows = [
    { notice_type: 'spd', employee_name: 'Zed', due_date: '2026-12-01' },
    { notice_type: 'cobra', employee_name: 'Amy', due_date: '2026-12-01' },
  ];
  const ranked = rankOverdue(rows, '2026-12-17');
  assert.deepEqual(ranked.map((r) => r.employee_name), ['Amy', 'Zed']);
});

test('rankOverdue drops rows with no due_date or an unknown notice_type', () => {
  const rows = [
    { notice_type: 'spd', employee_name: 'Amy', due_date: null },
    { notice_type: 'unknown', employee_name: 'Bo', due_date: '2026-12-01' },
    { notice_type: 'cobra', employee_name: 'Cy', due_date: '2026-12-01' },
  ];
  const ranked = rankOverdue(rows, '2026-12-17');
  assert.deepEqual(ranked.map((r) => r.employee_name), ['Cy']);
});

test('rankOverdue rejects a non-ISO asOf date', () => {
  assert.throws(() => rankOverdue([], 'not-a-date'), /asOf must be YYYY-MM-DD/);
});
