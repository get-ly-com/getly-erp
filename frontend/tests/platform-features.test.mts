import test from 'node:test';
import assert from 'node:assert/strict';
import type { Flag, FlagHistory, FlagForm } from '@/lib/platformFeatures';
import {
  EMPTY_FLAG, ROLLOUT_HELP, ROLLOUT_LABEL, flagParams, flagProblems, flagToForm, historyLine, limitFormProblems, reachLine, rolloutLine
} from '@/lib/platformFeatures';

const form = (over: Partial<FlagForm> = {}): FlagForm => ({ ...EMPTY_FLAG, key: 'sales.quote_builder', title: 'Quote builder', ...over });

test('flag form: a good flag has no problems and is sent trimmed and lower-cased', () => {
  assert.equal(flagProblems(form()), null);
  const p = flagParams(form({ key: '  Sales.Quote_Builder ', title: ' Quote builder ', reason: '  ' }));
  assert.equal(p.p_key, 'sales.quote_builder');
  assert.equal(p.p_title, 'Quote builder');
  assert.equal(p.p_reason, null);
  assert.equal(p.p_percent, 0, 'percent is only sent for a percent rollout');
  assert.equal(flagParams(form({ rollout: 'percent', percent: '25' })).p_percent, 25);
});

test('flag form: refuses bad keys, short titles and percents outside 1-99 (same rules as the database)', () => {
  for (const key of ['ab', 'Bad Key', '1starts.with_digit', 'trailing.', 'a..b', 'x'.repeat(61)]) {
    assert.ok(flagProblems(form({ key }))?.key, `key ${key} should be refused`);
  }
  assert.equal(flagProblems(form({ key: 'Sales.Quote' })), null, 'upper case is lower-cased before checking');
  assert.ok(flagProblems(form({ title: 'ab' }))?.title);
  for (const percent of ['0', '100', '', '5.5', 'abc']) assert.ok(flagProblems(form({ rollout: 'percent', percent }))?.percent, `percent ${percent}`);
  assert.equal(flagProblems(form({ rollout: 'percent', percent: '99' })), null);
  assert.equal(flagProblems(form({ rollout: 'all', percent: '0' })), null, 'percent is ignored unless the rollout is percent');
  assert.ok(flagProblems(form({ description: 'x'.repeat(601) }))?.description);
});

test('rollout words cover every rollout and percent says the share', () => {
  for (const r of ['off', 'cohort', 'percent', 'all'] as const) {
    assert.ok(ROLLOUT_LABEL[r] && ROLLOUT_HELP[r], r);
  }
  assert.equal(rolloutLine({ rollout: 'percent', percent: 30 }), '30% of companies, plus early access');
  assert.equal(rolloutLine({ rollout: 'cohort', percent: 0 }), 'Early access only');
  assert.equal(reachLine({ companies_on: 1, companies_total: 1 }), '1 of 1 company');
  assert.equal(reachLine({ companies_on: 12, companies_total: 1489 }), '12 of 1,489 companies');
});

test('history lines read as plain English', () => {
  const h = (action: string, detail: Record<string, any>, company: string | null = null): FlagHistory => ({ at: '', action, by: null, company, detail });
  assert.equal(historyLine(h('feature_flag_changed', { before: { rollout: 'cohort', percent: 0 }, after: { rollout: 'all', percent: 0 }, reason: 'ready' })),
    'Feature changed: Early access only → Everyone (ready)');
  assert.equal(historyLine(h('feature_flag_added', { before: null, after: { rollout: 'off', percent: 0 } })), 'Feature added: Off for everyone');
  assert.equal(historyLine(h('feature_flag_company_set', { after: true }, 'Alpha')), 'Company switched: Alpha on');
  assert.equal(historyLine(h('feature_flag_company_cleared', {}, 'Alpha')), 'Company back to the rule: Alpha');
});

test('editing a flag starts from its saved values, a new one from the empty form', () => {
  const f: Flag = { key: 'k.one', title: 'One', description: 'd', rollout: 'percent', percent: 20, fallback: true, early_access: false,
    updated_at: '', overrides_on: 0, overrides_off: 0, reach: { companies_on: 0, companies_total: 0 } };
  const out = flagToForm(f);
  assert.equal(out.percent, '20');
  assert.equal(out.earlyAccess, false);
  assert.equal(out.reason, '', 'a reason is never carried over');
  assert.deepEqual(flagToForm(null), EMPTY_FLAG);
});

test('limit form: empty means standard; numbers within the database bounds', () => {
  assert.equal(limitFormProblems('', ''), null);
  assert.equal(limitFormProblems('600', '50'), null);
  assert.ok(limitFormProblems('0', '')?.perMinute);
  assert.ok(limitFormProblems('60001', '')?.perMinute);
  assert.ok(limitFormProblems('', '6001')?.writesPerMinute);
  assert.ok(limitFormProblems('1e3', '')?.perMinute);
});
