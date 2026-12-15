// Account hierarchy and territory assignment. Pure and deterministic: no database, no clock, no randomness.
// Money is summed in whole cents so roll-ups do not drift.

const SIZE_BANDS = [
  { name: '1-10', max: 10 },
  { name: '11-50', max: 50 },
  { name: '51-200', max: 200 },
  { name: '201-1000', max: 1000 },
  { name: '1001+', max: Infinity }
];
const SIZE_BAND_NAMES = SIZE_BANDS.map((band) => band.name);
const MAX_RULE_VALUES = 500;
const MAX_PRIORITY = 100000;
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

const sizeBand = (employeeCount) => {
  if (employeeCount === null || employeeCount === undefined || employeeCount === '') return null;
  const count = Number(employeeCount);
  if (!Number.isFinite(count) || count < 0) return null;
  return SIZE_BANDS.find((band) => count <= band.max).name;
};

const normText = (value) => (typeof value === 'string' ? value.trim().toLowerCase() : '');
const normCountry = (value) => (typeof value === 'string' ? value.trim().toUpperCase() : '');
const normPostcode = (value) => (typeof value === 'string' ? value.replace(/\s+/g, '').toUpperCase() : '');

const stringList = (value, label, normalise) => {
  if (value === undefined || value === null) return [];
  if (!Array.isArray(value) || value.length > MAX_RULE_VALUES) throw new Error(`${label} must be a list of up to ${MAX_RULE_VALUES}`);
  const out = [];
  for (const item of value) {
    if (typeof item !== 'string' || item.length > 200) throw new Error(`${label} must be text`);
    const normalised = normalise(item);
    if (normalised && !out.includes(normalised)) out.push(normalised);
  }
  return out;
};

const parseRules = (rules, { isId } = {}) => {
  if (rules === undefined || rules === null) rules = {};
  if (typeof rules !== 'object' || Array.isArray(rules)) throw new Error('rules must be an object');
  const sizeBands = stringList(rules.size_bands, 'size_bands', (v) => v.trim());
  for (const band of sizeBands) {
    if (!SIZE_BAND_NAMES.includes(band)) throw new Error(`Unknown size band ${band}. Use ${SIZE_BAND_NAMES.join(', ')}`);
  }
  const accountIds = stringList(rules.account_ids, 'account_ids', (v) => v.trim().toLowerCase());
  if (isId && accountIds.some((id) => !isId(id))) throw new Error('account_ids must be account ids');
  if (rules.catch_all !== undefined && typeof rules.catch_all !== 'boolean') throw new Error('catch_all must be true or false');
  return {
    countries: stringList(rules.countries, 'countries', normCountry),
    regions: stringList(rules.regions, 'regions', normText),
    postcode_prefixes: stringList(rules.postcode_prefixes, 'postcode_prefixes', normPostcode),
    industries: stringList(rules.industries, 'industries', normText),
    size_bands: sizeBands,
    account_ids: accountIds,
    catch_all: rules.catch_all === true
  };
};

// Validates a territory body. partial=true allows missing fields (for updates).
const parseTerritory = (body, { isId, partial = false } = {}) => {
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw new Error('territory must be an object');
  const out = {};
  if (!partial || body.name !== undefined) {
    if (typeof body.name !== 'string' || !body.name.trim() || body.name.length > 200) throw new Error('Territory name is required');
    out.name = body.name.trim();
  }
  if (!partial || body.priority !== undefined) {
    const priority = Number(body.priority);
    if (!Number.isInteger(priority) || priority < 0 || priority > MAX_PRIORITY) {
      throw new Error(`priority must be a whole number from 0 to ${MAX_PRIORITY}`);
    }
    out.priority = priority;
  }
  if (!partial || body.rules !== undefined) out.rules = parseRules(body.rules, { isId });
  if (body.owner_id !== undefined) {
    const owner = body.owner_id === '' ? null : body.owner_id;
    if (owner !== null && (typeof owner !== 'string' || (isId && !isId(owner)))) throw new Error('owner_id must be a user id');
    out.owner_id = owner;
  }
  if (body.is_active !== undefined) {
    if (typeof body.is_active !== 'boolean') throw new Error('is_active must be true or false');
    out.is_active = body.is_active;
  }
  if (body.notes !== undefined) {
    if (body.notes !== null && (typeof body.notes !== 'string' || body.notes.length > 2000)) throw new Error('notes must be text');
    out.notes = body.notes;
  }
  return out;
};

const hasCriteria = (rules) =>
  rules.countries.length || rules.regions.length || rules.postcode_prefixes.length ||
  rules.industries.length || rules.size_bands.length;

// Returns how the record matches, or null. Named account wins first; then every given dimension must match.
const matchReason = (rules, record) => {
  const kind = record.kind || 'account';
  if (kind === 'account' && rules.account_ids.includes(String(record.id).toLowerCase())) return 'named_account';
  if (hasCriteria(rules)) {
    if (rules.countries.length && !rules.countries.includes(normCountry(record.country))) return null;
    if (rules.regions.length && !rules.regions.includes(normText(record.region))) return null;
    if (rules.postcode_prefixes.length) {
      const postcode = normPostcode(record.postcode);
      if (!postcode || !rules.postcode_prefixes.some((prefix) => postcode.startsWith(prefix))) return null;
    }
    if (rules.industries.length && !rules.industries.includes(normText(record.industry))) return null;
    if (rules.size_bands.length && !rules.size_bands.includes(sizeBand(record.employee_count))) return null;
    return 'rules';
  }
  return rules.catch_all ? 'catch_all' : null;
};

const orderTerritories = (territories) =>
  territories
    .filter((t) => t.is_active !== false)
    .map((t) => ({ ...t, rules: parseRules(t.rules) }))
    .sort((a, b) => (a.priority - b.priority) || byNameThenId(a, b));

// territories: [{ id, name, priority, owner_id, is_active, rules }]
// records: [{ id, kind: 'account'|'lead', country, region, postcode, industry, employee_count }]
const assignTerritories = (territories, records) => {
  const ordered = orderTerritories(territories);
  const matched = [];
  const unmatched = [];
  for (const record of records) {
    const hits = [];
    for (const territory of ordered) {
      const reason = matchReason(territory.rules, record);
      if (reason) hits.push({ territory, reason });
    }
    const kind = record.kind || 'account';
    if (!hits.length) {
      unmatched.push({ record_id: record.id, kind });
      continue;
    }
    const [first, ...rest] = hits;
    matched.push({
      record_id: record.id,
      kind,
      territory_id: first.territory.id,
      territory_name: first.territory.name,
      owner_id: first.territory.owner_id ?? null,
      matched_by: first.reason,
      also_matched: rest.map((hit) => hit.territory.id)
    });
  }
  // Same priority on more than one active territory: order then falls back to name, so flag it
  const byPriority = new Map();
  for (const territory of ordered) {
    if (!byPriority.has(territory.priority)) byPriority.set(territory.priority, []);
    byPriority.get(territory.priority).push(territory.id);
  }
  const priorityTies = [...byPriority.entries()]
    .filter(([, ids]) => ids.length > 1)
    .map(([priority, ids]) => ({ priority, territory_ids: ids }));
  return { matched, unmatched, priority_ties: priorityTies };
};

// ---------- rebalance ----------

// assignments: [{ record_id, kind, territory_id }] deals: [{ company_id, value, stage_kind }]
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
  for (const assignment of assignments) {
    if (perTerritory.has(assignment.territory_id)) add(perTerritory.get(assignment.territory_id), assignment);
  }
  const unassigned = blank();
  for (const id of unassignedAccountIds) add(unassigned, { record_id: id, kind: 'account' });

  const shape = (bucket) => ({
    accounts: bucket.accounts, leads: bucket.leads, open_deals: bucket.openDeals,
    open_pipeline: fromCents(bucket.open), won_revenue: fromCents(bucket.won)
  });

  const perOwner = new Map();
  for (const territory of sortedTerritories) {
    if (!territory.owner_id) continue;
    if (!perOwner.has(territory.owner_id)) perOwner.set(territory.owner_id, { ...blank(), territories: [] });
    const owner = perOwner.get(territory.owner_id);
    const bucket = perTerritory.get(territory.id);
    owner.accounts += bucket.accounts; owner.leads += bucket.leads; owner.open += bucket.open;
    owner.won += bucket.won; owner.openDeals += bucket.openDeals; owner.territories.push(territory.id);
  }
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
      return { territory_id: t.id, name: t.name, owner_id: t.owner_id ?? null, ...shape(bucket), pipeline_share_pct: share(bucket.open) };
    }),
    owners: ownerIds.map((id) => {
      const owner = perOwner.get(id);
      return {
        owner_id: id, territories: owner.territories, ...shape(owner),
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
  checkParentLink,
  buildAccountTree,
  findNode,
  ultimateParentId,
  sizeBand,
  parseRules,
  parseTerritory,
  assignTerritories,
  rebalanceReport
};
