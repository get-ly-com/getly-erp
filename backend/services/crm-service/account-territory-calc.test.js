const test = require('node:test');
const assert = require('node:assert/strict');
const {
  checkParentLink,
  buildAccountTree,
  ultimateParentId,
  sizeBand,
  parseTerritory,
  assignTerritories,
  rebalanceReport
} = require('./account-territory-calc');

const acct = (id, parent_id = null, extra = {}) => ({ id, name: id.toUpperCase(), parent_id, ...extra });

// ---------- hierarchy ----------

test('checkParentLink accepts a valid parent and clearing the parent', () => {
  const accounts = [acct('a'), acct('b', 'a'), acct('c')];
  assert.deepEqual(checkParentLink(accounts, 'c', 'a'), { ok: true });
  assert.deepEqual(checkParentLink(accounts, 'b', null), { ok: true });
});

test('checkParentLink rejects an account as its own parent', () => {
  const result = checkParentLink([acct('a')], 'a', 'a');
  assert.equal(result.ok, false);
  assert.equal(result.code, 'self');
});

test('checkParentLink rejects a parent that is a descendant (cycle)', () => {
  const accounts = [acct('a'), acct('b', 'a'), acct('c', 'b')];
  const result = checkParentLink(accounts, 'a', 'c');
  assert.equal(result.ok, false);
  assert.equal(result.code, 'cycle');
});

test('checkParentLink rejects a parent that does not exist in this tenant (orphan)', () => {
  const result = checkParentLink([acct('a')], 'a', 'zzz');
  assert.equal(result.ok, false);
  assert.equal(result.code, 'parent_not_found');
});

test('checkParentLink rejects an unknown child account', () => {
  const result = checkParentLink([acct('a')], 'nope', 'a');
  assert.equal(result.code, 'account_not_found');
});

test('buildAccountTree rolls open pipeline, won revenue, contacts and deals up to the ultimate parent', () => {
  const accounts = [acct('p'), acct('c1', 'p'), acct('c2', 'p'), acct('g', 'c1')];
  const deals = [
    { company_id: 'p', value: 100, stage_kind: 'open' },
    { company_id: 'c1', value: 50.25, stage_kind: 'open' },
    { company_id: 'g', value: 10.1, stage_kind: 'won' },
    { company_id: 'g', value: 999, stage_kind: 'lost' },
    { company_id: 'c2', value: null, stage_kind: 'open' }
  ];
  const contacts = [{ company_id: 'g' }, { company_id: 'c2' }, { company_id: 'p' }];
  const { roots, orphans, cycles } = buildAccountTree(accounts, deals, contacts);

  assert.equal(roots.length, 1);
  const root = roots[0];
  assert.equal(root.id, 'p');
  assert.deepEqual(root.rollup, { open_pipeline: 150.25, won_revenue: 10.1, contacts: 3, deals: 5, open_deals: 3, accounts: 4 });
  assert.deepEqual(root.own, { open_pipeline: 100, won_revenue: 0, contacts: 1, deals: 1, open_deals: 1 });
  const c1 = root.children.find((n) => n.id === 'c1');
  assert.deepEqual(c1.rollup, { open_pipeline: 50.25, won_revenue: 10.1, contacts: 1, deals: 3, open_deals: 1, accounts: 2 });
  assert.equal(c1.depth, 1);
  assert.equal(c1.children[0].depth, 2);
  assert.deepEqual(orphans, []);
  assert.deepEqual(cycles, []);
});

test('buildAccountTree treats an account whose parent is missing as a root and reports it', () => {
  const { roots, orphans } = buildAccountTree([acct('a', 'gone'), acct('b')], [], []);
  assert.deepEqual(roots.map((r) => r.id), ['a', 'b']);
  assert.deepEqual(orphans, [{ id: 'a', missing_parent_id: 'gone' }]);
});

test('buildAccountTree breaks a stored cycle and reports it instead of looping', () => {
  const { roots, cycles } = buildAccountTree([acct('a', 'b'), acct('b', 'a'), acct('c')], [], []);
  assert.deepEqual(cycles.map((c) => c.id).sort(), ['a', 'b']);
  const ids = [];
  const walk = (n) => { ids.push(n.id); n.children.forEach(walk); };
  roots.forEach(walk);
  assert.deepEqual(ids.sort(), ['a', 'b', 'c']);
});

test('buildAccountTree handles a 5,000-deep chain without recursion limits', () => {
  const accounts = [acct('n0')];
  for (let i = 1; i < 5000; i += 1) accounts.push(acct(`n${i}`, `n${i - 1}`));
  const deals = [{ company_id: 'n4999', value: 1, stage_kind: 'open' }];
  const { roots } = buildAccountTree(accounts, deals, []);
  assert.equal(roots.length, 1);
  assert.equal(roots[0].rollup.open_pipeline, 1);
  assert.equal(roots[0].rollup.accounts, 5000);
  assert.equal(ultimateParentId(accounts, 'n4999'), 'n0');
});

test('buildAccountTree orders siblings by name then id, deterministically', () => {
  const accounts = [{ id: '2', name: 'Beta', parent_id: null }, { id: '1', name: 'alpha', parent_id: null }, { id: '0', name: 'Beta', parent_id: null }];
  const { roots } = buildAccountTree(accounts, [], []);
  assert.deepEqual(roots.map((r) => r.id), ['1', '0', '2']);
});

test('ultimateParentId returns the account itself when it has no parent, and null when unknown', () => {
  assert.equal(ultimateParentId([acct('a')], 'a'), 'a');
  assert.equal(ultimateParentId([acct('a')], 'x'), null);
});

// ---------- territories ----------

test('sizeBand maps employee counts to fixed bands', () => {
  assert.equal(sizeBand(0), '1-10');
  assert.equal(sizeBand(10), '1-10');
  assert.equal(sizeBand(11), '11-50');
  assert.equal(sizeBand(200), '51-200');
  assert.equal(sizeBand(1000), '201-1000');
  assert.equal(sizeBand(1001), '1001+');
  assert.equal(sizeBand(null), null);
});

test('parseTerritory validates and normalises rules', () => {
  const t = parseTerritory({
    name: ' North ', priority: 2,
    rules: { countries: ['gb', 'GB'], postcode_prefixes: ['m1 '], industries: ['Retail'], size_bands: ['11-50'] }
  });
  assert.equal(t.name, 'North');
  assert.deepEqual(t.rules.countries, ['GB']);
  assert.deepEqual(t.rules.postcode_prefixes, ['M1']);
  assert.deepEqual(t.rules.industries, ['retail']);
  assert.throws(() => parseTerritory({ name: '', priority: 1, rules: {} }), /name/i);
  assert.throws(() => parseTerritory({ name: 'x', priority: -1, rules: {} }), /priority/i);
  assert.throws(() => parseTerritory({ name: 'x', priority: 1, rules: { size_bands: ['huge'] } }), /size band/i);
  assert.throws(() => parseTerritory({ name: 'x', priority: 1, rules: { account_ids: ['not-a-uuid'] } }, { isId: (v) => v.length === 36 }), /account/i);
});

const territories = [
  { id: 't-uk', name: 'UK', priority: 2, owner_id: 'u1', is_active: true, rules: { countries: ['GB'] } },
  { id: 't-mcr', name: 'Manchester', priority: 1, owner_id: 'u2', is_active: true, rules: { countries: ['GB'], postcode_prefixes: ['M'] } },
  { id: 't-named', name: 'Named', priority: 5, owner_id: 'u3', is_active: true, rules: { account_ids: ['acme'] } }
];

test('assignTerritories picks the first matching territory by priority', () => {
  const { matched, unmatched } = assignTerritories(territories, [
    { id: 'x', kind: 'account', country: 'gb', postcode: 'm1 2ab' },
    { id: 'y', kind: 'account', country: 'GB', postcode: 'SW1A 1AA' }
  ]);
  assert.equal(matched.find((m) => m.record_id === 'x').territory_id, 't-mcr');
  assert.deepEqual(matched.find((m) => m.record_id === 'x').also_matched, ['t-uk']);
  assert.equal(matched.find((m) => m.record_id === 'y').territory_id, 't-uk');
  assert.equal(matched.find((m) => m.record_id === 'y').owner_id, 'u1');
  assert.deepEqual(unmatched, []);
});

test('postcode prefix matching ignores case and spaces and does not match the middle', () => {
  const ts = [{ id: 't', name: 'T', priority: 1, is_active: true, rules: { postcode_prefixes: ['EC1'] } }];
  assert.equal(assignTerritories(ts, [{ id: 'a', postcode: 'ec1a 1bb' }]).matched.length, 1);
  assert.equal(assignTerritories(ts, [{ id: 'b', postcode: 'SE C1' }]).matched.length, 0);
  assert.equal(assignTerritories(ts, [{ id: 'c', postcode: null }]).matched.length, 0);
});

test('named accounts match by id even without other attributes', () => {
  const { matched } = assignTerritories(territories, [{ id: 'acme', kind: 'account' }]);
  assert.equal(matched[0].territory_id, 't-named');
  assert.equal(matched[0].matched_by, 'named_account');
});

test('named accounts do not match leads', () => {
  const { unmatched } = assignTerritories(territories, [{ id: 'acme', kind: 'lead' }]);
  assert.deepEqual(unmatched.map((u) => u.record_id), ['acme']);
});

test('priority ties are broken by name then id and reported', () => {
  const ts = [
    { id: 'b', name: 'Zeta', priority: 1, is_active: true, rules: { countries: ['AE'] } },
    { id: 'a', name: 'Alpha', priority: 1, is_active: true, rules: { countries: ['AE'] } }
  ];
  const { matched, priority_ties } = assignTerritories(ts, [{ id: 'r', country: 'AE' }]);
  assert.equal(matched[0].territory_id, 'a');
  assert.deepEqual(priority_ties, [{ priority: 1, territory_ids: ['a', 'b'] }]);
});

test('no territories leaves every record unmatched', () => {
  const { matched, unmatched } = assignTerritories([], [{ id: 'a', country: 'GB' }, { id: 'b' }]);
  assert.deepEqual(matched, []);
  assert.deepEqual(unmatched.map((u) => u.record_id), ['a', 'b']);
});

test('all given rule dimensions must match; inactive and empty-rule territories never match', () => {
  const ts = [
    { id: 'off', name: 'Off', priority: 0, is_active: false, rules: { countries: ['GB'] } },
    { id: 'empty', name: 'Empty', priority: 0, is_active: true, rules: {} },
    { id: 'big-retail', name: 'Big retail', priority: 1, is_active: true, rules: { industries: ['retail'], size_bands: ['201-1000', '1001+'], regions: ['Dubai'] } },
    { id: 'rest', name: 'Rest', priority: 9, is_active: true, rules: { catch_all: true } }
  ];
  const { matched } = assignTerritories(ts, [
    { id: 'a', industry: 'Retail', employee_count: 500, region: ' dubai ' },
    { id: 'b', industry: 'Retail', employee_count: 20, region: 'Dubai' },
    { id: 'c', country: 'GB' }
  ]);
  const by = Object.fromEntries(matched.map((m) => [m.record_id, m.territory_id]));
  assert.deepEqual(by, { a: 'big-retail', b: 'rest', c: 'rest' });
});

// ---------- rebalance ----------

test('rebalanceReport totals accounts and open pipeline per territory and owner', () => {
  const assignments = [
    { record_id: 'a1', kind: 'account', territory_id: 't1', owner_id: 'u1' },
    { record_id: 'a2', kind: 'account', territory_id: 't1', owner_id: 'u1' },
    { record_id: 'a3', kind: 'account', territory_id: 't2', owner_id: 'u2' },
    { record_id: 'l1', kind: 'lead', territory_id: 't2', owner_id: 'u2' }
  ];
  const ts = [{ id: 't1', name: 'One', owner_id: 'u1' }, { id: 't2', name: 'Two', owner_id: 'u2' }, { id: 't3', name: 'Three', owner_id: null }];
  const deals = [
    { company_id: 'a1', value: 300, stage_kind: 'open' },
    { company_id: 'a3', value: 100, stage_kind: 'open' },
    { company_id: 'a3', value: 50, stage_kind: 'won' },
    { company_id: 'zz', value: 7, stage_kind: 'open' }
  ];
  const report = rebalanceReport(ts, assignments, deals, ['zz']);
  const t1 = report.territories.find((t) => t.territory_id === 't1');
  assert.deepEqual(
    { accounts: t1.accounts, leads: t1.leads, open_pipeline: t1.open_pipeline, won_revenue: t1.won_revenue },
    { accounts: 2, leads: 0, open_pipeline: 300, won_revenue: 0 }
  );
  const t3 = report.territories.find((t) => t.territory_id === 't3');
  assert.equal(t3.accounts, 0);
  assert.equal(report.unassigned.accounts, 1);
  assert.equal(report.unassigned.open_pipeline, 7);
  assert.equal(report.totals.open_pipeline, 407);
  const u1 = report.owners.find((o) => o.owner_id === 'u1');
  assert.equal(u1.open_pipeline, 300);
  assert.equal(u1.status, 'over');
  assert.equal(report.owners.find((o) => o.owner_id === 'u2').status, 'under');
});

test('rebalanceReport with nothing assigned returns zeros, not NaN', () => {
  const report = rebalanceReport([], [], [], []);
  assert.deepEqual(report.territories, []);
  assert.deepEqual(report.owners, []);
  assert.equal(report.totals.open_pipeline, 0);
});
