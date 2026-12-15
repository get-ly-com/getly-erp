// Account hierarchy, territory request mapping and workload report. Pure and deterministic: no database, no clock.
// Money is summed in whole cents so roll-ups do not drift.

const SIZE_BANDS = [
  { name: '1-10', max: 10 },
  { name: '11-50', max: 50 },
  { name: '51-200', max: 200 },
  { name: '201-1000', max: 1000 },
  { name: '1001+', max: Infinity }
];
const SIZE_BAND_NAMES = SIZE_BANDS.map((band) => band.name);
const MAX_RULES = 500; // crm.save_territory accepts up to 500 rules
const MAX_REPS = 100; // and up to 100 reps
const ASSIGN_MODES = ['owner', 'round_robin', 'least_loaded', 'queue'];
const RULE_KINDS = ['country', 'region', 'postcode', 'industry', 'size', 'account'];
const REBALANCE_TOLERANCE = 0.2; // an owner more than 20% above or below the mean is flagged

const toCents = (value) => {
  const number = Number(value);
  return Number.isFinite(number) ? Math.round(number * 100) : 0;
};
const fromCents = (cents) => cents / 100;

const byNameThenId = (a, b) => {
  const nameA = String(a.name ?? '').toLowerCase();
  const nameB = String(b.name ?? '').toLowerCase();
  if (nameA !== nameB) return nameA < nameB ? -1 : 1;
  return String(a.id) < String(b.id) ? -1 : String(a.id) > String(b.id) ? 1 : 0;
};

const indexById = (accounts) => new Map(accounts.map((account) => [account.id, account]));

// ---------- hierarchy ----------

// Can childId be placed under parentId? parentId null clears the link.
const checkParentLink = (accounts, childId, parentId) => {
  const byId = indexById(accounts);
  if (!byId.has(childId)) return { ok: false, code: 'account_not_found', message: 'Account not found' };
  if (parentId === null || parentId === undefined) return { ok: true };
  if (parentId === childId) return { ok: false, code: 'self', message: 'An account cannot be its own parent' };
  if (!byId.has(parentId)) return { ok: false, code: 'parent_not_found', message: 'Parent account not found' };
  // Walk up from the new parent; reaching the child means the child would sit under itself
  const seen = new Set();
  let current = parentId;
  while (current !== null && current !== undefined && byId.has(current) && !seen.has(current)) {
    if (current === childId) {
      return { ok: false, code: 'cycle', message: 'An account cannot sit under one of its own child accounts' };
    }
    seen.add(current);
    current = byId.get(current).parent_id ?? null;
  }
  return { ok: true };
};

const ultimateParentId = (accounts, id) => {
  const byId = indexById(accounts);
  if (!byId.has(id)) return null;
  const seen = new Set([id]);
  let current = id;
  for (;;) {
    const parent = byId.get(current).parent_id ?? null;
    if (parent === null || !byId.has(parent) || seen.has(parent)) return current;
    seen.add(parent);
    current = parent;
  }
};

const emptyOwn = () => ({ open: 0, won: 0, contacts: 0, deals: 0, openDeals: 0 });

const ownFigures = (deals, contacts) => {
  const own = new Map();
  const get = (id) => {
    if (!own.has(id)) own.set(id, emptyOwn());
    return own.get(id);
  };
  for (const deal of deals) {
    if (deal.company_id === null || deal.company_id === undefined) continue;
    const figures = get(deal.company_id);
    figures.deals += 1;
    if (deal.stage_kind === 'open') {
      figures.open += toCents(deal.value);
      figures.openDeals += 1;
    } else if (deal.stage_kind === 'won') {
      figures.won += toCents(deal.value);
    }
  }
  for (const contact of contacts) {
    if (contact.company_id !== null && contact.company_id !== undefined) get(contact.company_id).contacts += 1;
  }
  return own;
};

// Finds accounts whose parent chain loops back on itself (stored data that skipped the trigger)
const findCycleMembers = (accounts, byId) => {
  const state = new Map(); // id -> 'done' | number (walk number)
  const inCycle = new Set();
  let walk = 0;
  for (const account of accounts) {
    if (state.has(account.id)) continue;
    walk += 1;
    const path = [];
    let current = account.id;
    while (current !== null && current !== undefined && byId.has(current) && !state.has(current)) {
      state.set(current, walk);
      path.push(current);
      current = byId.get(current).parent_id ?? null;
    }
    if (current !== null && current !== undefined && state.get(current) === walk) {
      for (let i = path.indexOf(current); i < path.length; i += 1) inCycle.add(path[i]);
    }
    for (const id of path) state.set(id, 'done');
  }
  return inCycle;
};

// accounts: [{ id, name, parent_id, ...}] deals: [{ company_id, value, stage_kind }] contacts: [{ company_id }]
// Returns nested roots with own and rolled-up figures. Missing parents and stored loops become roots and are reported.
const buildAccountTree = (accounts, deals = [], contacts = []) => {
  const byId = indexById(accounts);
  const own = ownFigures(deals, contacts);
  const cycleMembers = findCycleMembers(accounts, byId);
  const orphans = [];
  const cycles = [];

  const nodes = new Map();
  for (const account of [...accounts].sort(byNameThenId)) {
    nodes.set(account.id, { ...account, depth: 0, children: [] });
  }

  const roots = [];
  for (const account of [...accounts].sort(byNameThenId)) {
    const node = nodes.get(account.id);
    const parentId = account.parent_id ?? null;
    if (cycleMembers.has(account.id)) {
      cycles.push({ id: account.id, parent_id: parentId });
      roots.push(node);
    } else if (parentId === null) {
      roots.push(node);
    } else if (!byId.has(parentId)) {
      orphans.push({ id: account.id, missing_parent_id: parentId });
      roots.push(node);
    } else {
      nodes.get(parentId).children.push(node);
    }
  }

  // Iterative post-order walk: deep trees must not hit the call stack limit
  const finished = [];
  const stack = roots.map((root) => ({ node: root, depth: 0 }));
  while (stack.length) {
    const { node, depth } = stack.pop();
    node.depth = depth;
    finished.push(node);
    for (const child of node.children) stack.push({ node: child, depth: depth + 1 });
  }
  for (let i = finished.length - 1; i >= 0; i -= 1) {
    const node = finished[i];
    const figures = own.get(node.id) || emptyOwn();
    const sum = { open: figures.open, won: figures.won, contacts: figures.contacts, deals: figures.deals, openDeals: figures.openDeals, accounts: 1 };
    for (const child of node.children) {
      const c = child._sum;
      sum.open += c.open; sum.won += c.won; sum.contacts += c.contacts;
      sum.deals += c.deals; sum.openDeals += c.openDeals; sum.accounts += c.accounts;
    }
    node._sum = sum;
    node.own = {
      open_pipeline: fromCents(figures.open), won_revenue: fromCents(figures.won),
      contacts: figures.contacts, deals: figures.deals, open_deals: figures.openDeals
    };
  }
  for (const node of finished) {
    const s = node._sum;
    node.rollup = {
      open_pipeline: fromCents(s.open), won_revenue: fromCents(s.won), contacts: s.contacts,
      deals: s.deals, open_deals: s.openDeals, accounts: s.accounts
    };
    delete node._sum;
  }
  return { roots, orphans, cycles };
};

// Finds a node anywhere in the tree (iterative)
const findNode = (roots, id) => {
  const stack = [...roots];
  while (stack.length) {
    const node = stack.pop();
    if (node.id === id) return node;
    stack.push(...node.children);
  }
  return null;
};


// ---------- territories ----------
// Matching, routing and owner picking live in the database (crm.territory_match, crm.route_facts,
// crm.territory_owner, crm.save_territory). This section only turns request bodies into the
// crm.save_territory payload and reads crm.territories_overview back in a friendly shape.

const sizeBandRange = (name) => {
  const index = SIZE_BAND_NAMES.indexOf(name);
  if (index < 0) return null;
  const min = index === 0 ? 0 : SIZE_BANDS[index - 1].max + 1;
  const max = SIZE_BANDS[index].max === Infinity ? null : SIZE_BANDS[index].max;
  return { size_min: min, size_max: max };
};

const cleanText = (value, label) => {
  if (typeof value !== 'string' || !value.trim() || value.trim().length > 100) {
    throw new Error(`${label} must be text of up to 100 characters`);
  }
  return value.trim();
};

const listOf = (value, label) => {
  if (value === undefined || value === null) return [];
  if (!Array.isArray(value)) throw new Error(`${label} must be a list`);
  return value;
};

const sizeNumber = (value) => {
  if (value === undefined || value === null || value === '') return null;
  const n = Number(value);
  if (!Number.isInteger(n) || n < 0) throw new Error('Company sizes must be whole numbers of staff');
  return n;
};

// One rule in the live crm.territory_rules shape: { kind, value?, size_min?, size_max?, company_id? }
const liveRule = (rule, isId) => {
  if (!rule || typeof rule !== 'object' || Array.isArray(rule)) throw new Error('Each rule must be an object');
  if (!RULE_KINDS.includes(rule.kind)) throw new Error(`Rule kind must be one of ${RULE_KINDS.join(', ')}`);
  if (rule.kind === 'account') {
    if (typeof rule.company_id !== 'string' || (isId && !isId(rule.company_id))) throw new Error('Choose a company for each named account');
    return { kind: 'account', company_id: rule.company_id };
  }
  if (rule.kind === 'size') {
    const min = sizeNumber(rule.size_min);
    const max = sizeNumber(rule.size_max);
    if (min === null && max === null) throw new Error('Enter the smallest or largest company size');
    if (min !== null && max !== null && min > max) throw new Error('The smallest company size must not be above the largest');
    return { kind: 'size', size_min: min, size_max: max };
  }
  const value = cleanText(rule.value, `${rule.kind} rule`);
  if (rule.kind === 'postcode' && !/[A-Za-z0-9]/.test(value)) throw new Error('Enter a postcode prefix with letters or numbers');
  return { kind: rule.kind, value };
};

// Accepts the live list shape, or the grouped shape
// { countries[], regions[], postcode_prefixes[], industries[], size_bands[], account_ids[] } and turns it into the list.
const toLiveRules = (rules, { isId } = {}) => {
  if (rules === undefined || rules === null) return [];
  let list;
  if (Array.isArray(rules)) {
    list = rules.map((rule) => liveRule(rule, isId));
  } else if (typeof rules === 'object') {
    list = [];
    for (const v of listOf(rules.countries, 'countries')) list.push(liveRule({ kind: 'country', value: typeof v === 'string' ? v.toUpperCase() : v }, isId));
    for (const v of listOf(rules.regions, 'regions')) list.push(liveRule({ kind: 'region', value: v }, isId));
    for (const v of listOf(rules.postcode_prefixes, 'postcode_prefixes')) list.push(liveRule({ kind: 'postcode', value: v }, isId));
    for (const v of listOf(rules.industries, 'industries')) list.push(liveRule({ kind: 'industry', value: v }, isId));
    for (const band of listOf(rules.size_bands, 'size_bands')) {
      const range = sizeBandRange(band);
      if (!range) throw new Error(`Unknown size band ${band}. Use ${SIZE_BAND_NAMES.join(', ')}`);
      list.push({ kind: 'size', ...range });
    }
    for (const id of listOf(rules.account_ids, 'account_ids')) list.push(liveRule({ kind: 'account', company_id: id }, isId));
  } else {
    throw new Error('rules must be a list or an object');
  }
  // Drop exact duplicates so the saved list stays tidy
  const seen = new Set();
  const unique = list.filter((rule) => {
    const key = JSON.stringify([rule.kind, String(rule.value ?? '').toLowerCase(), rule.size_min ?? null, rule.size_max ?? null, rule.company_id ?? null]);
    if (seen.has(key)) return false;
    seen.add(key);
    return true;
  });
  if (unique.length > MAX_RULES) throw new Error(`Add up to ${MAX_RULES} rules`);
  return unique;
};

const toReps = (reps, isId) => {
  const list = listOf(reps, 'reps').map((rep) => (rep && typeof rep === 'object' ? rep.user_id : rep));
  if (list.some((id) => typeof id !== 'string' || (isId && !isId(id)))) throw new Error('reps must be user ids');
  const unique = [...new Set(list)];
  if (unique.length > MAX_REPS) throw new Error(`Add up to ${MAX_REPS} reps`);
  return unique;
};

const optionalId = (value, label, isId) => {
  if (value === '' || value === null) return null;
  if (typeof value !== 'string' || (isId && !isId(value))) throw new Error(`${label} must be an id`);
  return value;
};

// Builds the crm.save_territory payload. existing (from crm.territories_overview) is merged in for updates,
// because save_territory rewrites every field, rule and rep it is given.
// Aliases kept for older callers: is_active -> active, notes -> description, catch_all -> is_default.
const toSaveTerritoryPayload = (body, existing = null, { isId } = {}) => {
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw new Error('territory must be an object');
  const pickField = (name, alias) => (body[name] !== undefined ? body[name] : alias !== undefined ? body[alias] : undefined);
  const base = existing
    ? {
      id: existing.id, name: existing.name, parent_id: existing.parent_id ?? null, description: existing.description ?? null,
      assign_mode: existing.assign_mode, owner_id: existing.owner_id ?? null, manager_id: existing.manager_id ?? null,
      is_default: existing.is_default === true, active: existing.active !== false,
      rules: (existing.rules || []).map((r) => liveRule(r)), reps: [...(existing.reps || [])]
    }
    : { name: undefined, parent_id: null, description: null, assign_mode: 'round_robin', owner_id: null, manager_id: null,
      is_default: false, active: true, rules: [], reps: [] };
  const out = { ...base };

  if (body.name !== undefined || !existing) {
    if (typeof body.name !== 'string' || !body.name.trim() || body.name.trim().length > 100) {
      throw new Error('Enter a territory name (up to 100 characters)');
    }
    out.name = body.name.trim();
  }
  const description = pickField('description', 'notes');
  if (description !== undefined) {
    if (description !== null && (typeof description !== 'string' || description.length > 2000)) {
      throw new Error('Keep the description under 2,000 characters');
    }
    out.description = description === null || !description.trim() ? null : description.trim();
  }
  if (body.assign_mode !== undefined) {
    if (!ASSIGN_MODES.includes(body.assign_mode)) throw new Error(`assign_mode must be one of ${ASSIGN_MODES.join(', ')}`);
    out.assign_mode = body.assign_mode;
  }
  for (const field of ['parent_id', 'owner_id', 'manager_id']) {
    if (body[field] !== undefined) out[field] = optionalId(body[field], field, isId);
  }
  const active = pickField('active', 'is_active');
  if (active !== undefined) {
    if (typeof active !== 'boolean') throw new Error('active must be true or false');
    out.active = active;
  }
  let isDefault = body.is_default;
  if (isDefault === undefined && body.rules && !Array.isArray(body.rules) && body.rules.catch_all !== undefined) {
    isDefault = body.rules.catch_all;
  }
  if (isDefault !== undefined) {
    if (typeof isDefault !== 'boolean') throw new Error('is_default must be true or false');
    out.is_default = isDefault;
  }
  if (body.rules !== undefined) out.rules = toLiveRules(body.rules, { isId });
  if (body.reps !== undefined) out.reps = toReps(body.reps, isId);
  if (existing && out.id && out.parent_id === out.id) throw new Error('A territory cannot sit under itself');
  if (out.assign_mode === 'owner' && !out.owner_id) throw new Error('Choose the territory owner');
  if (['round_robin', 'least_loaded'].includes(out.assign_mode) && !out.reps.length) {
    throw new Error('Add at least one rep to take turns');
  }
  if (!existing) delete out.id;
  return out;
};

// Adds the older field names next to the live ones so either reads correctly
const withAliases = (territory) => ({ ...territory, is_active: territory.active !== false, notes: territory.description ?? null });

// ---------- rebalance ----------
// Workload per territory and per record owner (owners come from the records, because round-robin and
// least-loaded territories spread work across reps, not only the territory owner).

// assignments: [{ record_id, kind, territory_id, owner_id }] deals: [{ company_id, value, stage_kind }]
// unassignedAccountIds: accounts with no territory
const rebalanceReport = (territories, assignments, deals, unassignedAccountIds = []) => {
  const dealsByAccount = new Map();
  for (const deal of deals) {
    if (!dealsByAccount.has(deal.company_id)) dealsByAccount.set(deal.company_id, { open: 0, won: 0, openDeals: 0 });
    const sums = dealsByAccount.get(deal.company_id);
    if (deal.stage_kind === 'open') { sums.open += toCents(deal.value); sums.openDeals += 1; }
    if (deal.stage_kind === 'won') sums.won += toCents(deal.value);
  }
  const blank = () => ({ accounts: 0, leads: 0, open: 0, won: 0, openDeals: 0 });
  const add = (bucket, assignment) => {
    if (assignment.kind === 'lead') { bucket.leads += 1; return; }
    bucket.accounts += 1;
    const sums = dealsByAccount.get(assignment.record_id);
    if (sums) { bucket.open += sums.open; bucket.won += sums.won; bucket.openDeals += sums.openDeals; }
  };

  const sortedTerritories = [...territories].sort(byNameThenId);
  const perTerritory = new Map(sortedTerritories.map((t) => [t.id, blank()]));
  const perOwner = new Map();
  for (const assignment of assignments) {
    if (!perTerritory.has(assignment.territory_id)) continue;
    add(perTerritory.get(assignment.territory_id), assignment);
    if (!assignment.owner_id) continue;
    if (!perOwner.has(assignment.owner_id)) perOwner.set(assignment.owner_id, { ...blank(), territories: new Set() });
    const owner = perOwner.get(assignment.owner_id);
    add(owner, assignment);
    owner.territories.add(assignment.territory_id);
  }
  const unassigned = blank();
  for (const id of unassignedAccountIds) add(unassigned, { record_id: id, kind: 'account' });

  const shape = (bucket) => ({
    accounts: bucket.accounts, leads: bucket.leads, open_deals: bucket.openDeals,
    open_pipeline: fromCents(bucket.open), won_revenue: fromCents(bucket.won)
  });

  const ownerIds = [...perOwner.keys()].sort();
  const meanOpen = ownerIds.length ? ownerIds.reduce((sum, id) => sum + perOwner.get(id).open, 0) / ownerIds.length : 0;
  const status = (open) => {
    if (meanOpen === 0) return 'balanced';
    if (open > meanOpen * (1 + REBALANCE_TOLERANCE)) return 'over';
    if (open < meanOpen * (1 - REBALANCE_TOLERANCE)) return 'under';
    return 'balanced';
  };

  const totalsCents = [...perTerritory.values(), unassigned].reduce(
    (sum, bucket) => ({ open: sum.open + bucket.open, won: sum.won + bucket.won, accounts: sum.accounts + bucket.accounts, leads: sum.leads + bucket.leads }),
    { open: 0, won: 0, accounts: 0, leads: 0 }
  );
  const share = (cents) => (totalsCents.open ? Math.round((cents / totalsCents.open) * 10000) / 100 : 0);

  return {
    territories: sortedTerritories.map((t) => {
      const bucket = perTerritory.get(t.id);
      return {
        territory_id: t.id, name: t.name, owner_id: t.owner_id ?? null, assign_mode: t.assign_mode ?? null,
        ...shape(bucket), pipeline_share_pct: share(bucket.open)
      };
    }),
    owners: ownerIds.map((id) => {
      const owner = perOwner.get(id);
      return {
        owner_id: id, territories: [...owner.territories].sort(), ...shape(owner),
        pipeline_share_pct: share(owner.open), status: status(owner.open)
      };
    }),
    unassigned: shape(unassigned),
    totals: {
      accounts: totalsCents.accounts, leads: totalsCents.leads,
      open_pipeline: fromCents(totalsCents.open), won_revenue: fromCents(totalsCents.won),
      mean_owner_open_pipeline: Math.round(meanOpen) / 100, tolerance_pct: REBALANCE_TOLERANCE * 100
    }
  };
};

module.exports = {
  SIZE_BAND_NAMES,
  ASSIGN_MODES,
  checkParentLink,
  buildAccountTree,
  findNode,
  ultimateParentId,
  sizeBandRange,
  toLiveRules,
  toSaveTerritoryPayload,
  withAliases,
  rebalanceReport
};
