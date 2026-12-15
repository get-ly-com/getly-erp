const test = require('node:test');
const assert = require('node:assert/strict');
const {
  checkParentLink,
  buildAccountTree,
  ultimateParentId,
  sizeBandRange,
  toLiveRules,
  toSaveTerritoryPayload,
  withAliases,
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

// ---------- territories (mapping to the live crm.save_territory payload) ----------

const ID = (n) => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;
const isId = (v) => /^[0-9a-f-]{36}$/.test(v);

test('sizeBandRange turns a size band into staff numbers', () => {
  assert.deepEqual(sizeBandRange('1-10'), { size_min: 0, size_max: 10 });
  assert.deepEqual(sizeBandRange('11-50'), { size_min: 11, size_max: 50 });
  assert.deepEqual(sizeBandRange('1001+'), { size_min: 1001, size_max: null });
  assert.equal(sizeBandRange('huge'), null);
});

test('toLiveRules accepts the live list shape and checks each rule', () => {
  const rules = toLiveRules([
    { kind: 'country', value: ' GB ' },
    { kind: 'size', size_min: 10 },
    { kind: 'account', company_id: ID(1) }
  ], { isId });
  assert.deepEqual(rules, [
    { kind: 'country', value: 'GB' },
    { kind: 'size', size_min: 10, size_max: null },
    { kind: 'account', company_id: ID(1) }
  ]);
  assert.throws(() => toLiveRules([{ kind: 'planet', value: 'x' }]), /kind/);
  assert.throws(() => toLiveRules([{ kind: 'size' }]), /size/i);
  assert.throws(() => toLiveRules([{ kind: 'size', size_min: 9, size_max: 3 }]), /smallest/);
  assert.throws(() => toLiveRules([{ kind: 'postcode', value: '--' }]), /postcode/i);
  assert.throws(() => toLiveRules([{ kind: 'region', value: 'x'.repeat(101) }]), /100/);
  assert.throws(() => toLiveRules([{ kind: 'account', company_id: 'nope' }], { isId }), /company/);
});

test('toLiveRules turns the grouped shape into live rules and drops duplicates', () => {
  const rules = toLiveRules({
    countries: ['gb', 'GB'], postcode_prefixes: ['M1'], industries: ['Retail'], size_bands: ['11-50'], account_ids: [ID(2)]
  }, { isId });
  assert.deepEqual(rules, [
    { kind: 'country', value: 'GB' },
    { kind: 'postcode', value: 'M1' },
    { kind: 'industry', value: 'Retail' },
    { kind: 'size', size_min: 11, size_max: 50 },
    { kind: 'account', company_id: ID(2) }
  ]);
  assert.throws(() => toLiveRules({ size_bands: ['huge'] }), /size band/i);
  assert.throws(() => toLiveRules('x'), /list or an object/);
});

test('toSaveTerritoryPayload builds a new territory and maps the older field names', () => {
  const payload = toSaveTerritoryPayload({
    name: ' North ', notes: 'Main patch', is_active: false, assign_mode: 'owner', owner_id: ID(9),
    rules: { countries: ['GB'], catch_all: true }
  }, null, { isId });
  assert.deepEqual(payload, {
    name: 'North', parent_id: null, description: 'Main patch', assign_mode: 'owner', owner_id: ID(9), manager_id: null,
    is_default: true, active: false, rules: [{ kind: 'country', value: 'GB' }], reps: []
  });
  assert.equal('id' in payload, false);
});

test('toSaveTerritoryPayload enforces the live rules for names, modes and reps', () => {
  assert.throws(() => toSaveTerritoryPayload({ name: '' }), /name/);
  assert.throws(() => toSaveTerritoryPayload({ name: 'x'.repeat(101), assign_mode: 'queue' }), /name/);
  assert.throws(() => toSaveTerritoryPayload({ name: 'x', assign_mode: 'random' }), /assign_mode/);
  assert.throws(() => toSaveTerritoryPayload({ name: 'x', assign_mode: 'owner' }), /owner/);
  // round_robin is the live default and needs reps
  assert.throws(() => toSaveTerritoryPayload({ name: 'x' }), /rep/);
  const ok = toSaveTerritoryPayload({ name: 'x', reps: [ID(3), { user_id: ID(4) }, ID(3)] }, null, { isId });
  assert.deepEqual(ok.reps, [ID(3), ID(4)]);
  assert.equal(ok.assign_mode, 'round_robin');
  assert.throws(() => toSaveTerritoryPayload({ name: 'x', assign_mode: 'queue', is_active: 'yes' }), /active/);
});

test('toSaveTerritoryPayload merges a partial update with the saved territory, keeping rules and reps', () => {
  const existing = {
    id: ID(5), name: 'UK', parent_id: null, description: 'Old', assign_mode: 'round_robin', owner_id: null, manager_id: ID(8),
    is_default: false, active: true, next_turn: 2,
    rules: [{ id: ID(6), kind: 'country', value: 'GB', size_min: null, size_max: null, company_id: null, company: null }],
    reps: [ID(3)]
  };
  const payload = toSaveTerritoryPayload({ notes: 'New' }, existing, { isId });
  assert.deepEqual(payload, {
    id: ID(5), name: 'UK', parent_id: null, description: 'New', assign_mode: 'round_robin', owner_id: null, manager_id: ID(8),
    is_default: false, active: true, rules: [{ kind: 'country', value: 'GB' }], reps: [ID(3)]
  });
  assert.throws(() => toSaveTerritoryPayload({ parent_id: ID(5) }, existing, { isId }), /itself/);
  assert.throws(() => toSaveTerritoryPayload({ reps: [] }, existing, { isId }), /rep/);
});

test('withAliases adds is_active and notes next to the live names', () => {
  assert.deepEqual(withAliases({ id: 't', active: false, description: 'd' }), { id: 't', active: false, description: 'd', is_active: false, notes: 'd' });
});

// ---------- rebalance ----------

test('rebalanceReport totals accounts and open pipeline per territory and per record owner', () => {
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
  assert.deepEqual(u1.territories, ['t1']);
  const u2 = report.owners.find((o) => o.owner_id === 'u2');
  assert.equal(u2.status, 'under');
  assert.equal(u2.leads, 1);
});

test('rebalanceReport counts work by the record owner, so reps sharing a territory each get their own row', () => {
  const ts = [{ id: 't1', name: 'One', owner_id: 'boss', assign_mode: 'round_robin' }];
  const assignments = [
    { record_id: 'a1', kind: 'account', territory_id: 't1', owner_id: 'r1' },
    { record_id: 'a2', kind: 'account', territory_id: 't1', owner_id: 'r2' },
    { record_id: 'a3', kind: 'account', territory_id: 't1', owner_id: null }
  ];
  const deals = [{ company_id: 'a1', value: 100, stage_kind: 'open' }, { company_id: 'a2', value: 100, stage_kind: 'open' }];
  const report = rebalanceReport(ts, assignments, deals, []);
  assert.deepEqual(report.owners.map((o) => [o.owner_id, o.accounts, o.status]), [['r1', 1, 'balanced'], ['r2', 1, 'balanced']]);
  assert.equal(report.territories[0].accounts, 3);
  assert.equal(report.territories[0].assign_mode, 'round_robin');
});

test('rebalanceReport with nothing assigned returns zeros, not NaN', () => {
  const report = rebalanceReport([], [], [], []);
  assert.deepEqual(report.territories, []);
  assert.deepEqual(report.owners, []);
  assert.equal(report.totals.open_pipeline, 0);
});
