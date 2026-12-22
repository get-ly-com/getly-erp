import test from 'node:test';
import assert from 'node:assert/strict';
import { EMPTY_OP, type Op, formFromAi, opFilter, opParams, opProblems, opTitle, readInstruction, readyCount, resultLine, stateText } from '@/lib/platformOperator';
import { healthLine, stopProblems, stopRuleLine } from '@/lib/platformFeatures';

const FEATURES = [{ key: 'docs.box', title: 'Box' }, { key: 'docs.box_two', title: 'Box two' }];
const read = (words: string) => readInstruction(words, FEATURES);

test('reads the founder’s own example', () => {
  const f = read('extend trial 7 days for all UAE cleaning companies');
  assert.deepEqual(f, { ...EMPTY_OP, days: '7', country: 'AE', trade: 'cleaning' });
  assert.equal(opProblems(f!), null);
  assert.deepEqual(opFilter(f!), { env: 'live', country: 'AE', trade: 'cleaning' });
  assert.deepEqual(opParams(f!), { days: 7 });
});

test('reads weeks, plans, sizes, names and test companies', () => {
  assert.equal(read('Give every trial 2 more weeks in Saudi Arabia')?.days, '14');
  const space = read('set file space to 10 GB for all paid companies')!;
  assert.deepEqual([space.action, space.gb, space.plan, space.trade, space.all], ['space_set', '10', 'paid', '', false]);
  assert.equal(read('give 20gb to "Bright Clean"')?.name, 'Bright Clean');
  assert.equal(read('extend trial 3 days for all test companies')?.env, 'test');
});

test('large numbers are read whole, never cut short', () => {
  assert.equal(read('Set file space to 1,500 GB for all paid companies')?.gb, '1500');
  for (const days of ['110', '365']) {
    const f = read(`extend trials by ${days} days for all companies`)!;
    assert.equal(f.days, days);
    assert.ok(opProblems(f)?.days);
  }
});

test('"all" must be said, and is never assumed', () => {
  assert.equal(read('extend trial 7 days for all companies')?.all, true);
  const vague = read('extend trial 7 days')!;
  assert.equal(vague.all, false);
  assert.ok(opProblems(vague)?.who);
});

test('switches the feature with the longest matching name', () => {
  const f = read('switch on box two for restaurant companies in the UK')!;
  assert.deepEqual([f.action, f.feature, f.on, f.country, f.trade], ['feature_set', 'docs.box_two', true, 'GB', 'restaurant']);
  assert.equal(read('turn off box for all companies')?.on, false);
});

test('does not guess at anything outside the list', () => {
  for (const words of ['delete all test companies', 'suspend everyone', 'email all UAE companies', 'shorten all trials by 7 days', 'switch on rockets for all companies', '']) assert.equal(read(words), null, words);
});

test('checks amounts before asking the database', () => {
  assert.ok(opProblems({ ...EMPTY_OP, all: true, days: '91' })?.days);
  assert.ok(opProblems({ ...EMPTY_OP, all: true, action: 'space_set', gb: '0' })?.gb);
  assert.ok(opProblems({ ...EMPTY_OP, all: true, action: 'feature_set' })?.feature);
  assert.ok(opProblems({ ...EMPTY_OP, days: '7', country: 'UAE' })?.country);
});

test('an AI answer is only a form: unknown actions, features and "all" are dropped', () => {
  assert.equal(formFromAi({ action: 'none' }, FEATURES), null);
  assert.equal(formFromAi({ action: 'constructor' }, FEATURES), null);
  const f = formFromAi({ action: 'feature_set', feature: 'made.up', country: 'uae', all: true, trade: 'Cleaning' }, FEATURES)!;
  assert.deepEqual([f.feature, f.country, f.all, f.trade], ['', '', false, 'cleaning']);
});

const op = (over: Partial<Op>): Op => ({ id: '1', action: 'trial_extend', params: { days: 7 }, filter: { env: 'live', country: 'AE' }, words: null, picked_by: 'rules', status: 'done', created_at: '', approved_at: null, undone_at: null, can_undo: true, items: [], ...over });
const item = (state: Op['items'][number]['state']) => ({ company: 'A', before: {}, after: {}, state, note: null });

test('says plainly what happened', () => {
  assert.equal(opTitle(op({})), 'Make running trials 7 days longer · AE · live companies');
  assert.equal(resultLine(op({ items: [item('done'), item('done'), item('changed')] })), 'Done for 2 companies. 1 company had changed, so nothing was done there.');
  assert.equal(readyCount(op({ items: [item('ready'), item('skipped')] })), 1);
  assert.equal(stateText('trial_extend', { trial: '2026-12-25T00:00:00Z', 'module:crm': '2026-12-31T10:00:00Z' }), 'ends 31 Dec 2026');
  assert.equal(stateText('space_set', { gb: null }), 'plan’s limit');
  assert.equal(stateText('feature_set', { on: false }), 'off');
});

test('feature health reads naturally and its rule is checked', () => {
  const h = { stop_percent: 10, stop_people: 5, people: 1, failed: 0, stops: [] };
  assert.equal(healthLine(h), '1 person opened it in the last 24 hours, none had an error.');
  assert.match(stopRuleLine(h), /10% of at least 5 people/);
  assert.equal(stopProblems('', '5'), null);
  assert.ok(stopProblems('0', '5')?.percent && stopProblems('10', '2')?.people);
});
