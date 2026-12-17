// Pure field validation and rollup math for two CRM gap-register items (category 25):
//   - Influence mapping: crm.deal_stakeholders (role/support level the rep sets themselves,
//     no AI-inferred scoring).
//   - Account-based marketing: crm.abm_lists / crm.abm_list_accounts (a named, curated set of
//     companies a campaign can target) plus a per-account engagement rollup for one campaign.
// No I/O and no AI/ML lives here -- just turning request bodies into row shapes, or throwing a
// user-facing message, and the pure math behind the engagement rollup. See account-abm.js for
// the routes that use these.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const STAKEHOLDER_ROLES = ['decision_maker', 'influencer', 'champion', 'blocker', 'user'];
const SUPPORT_MIN = 1;
const SUPPORT_MAX = 5;
const ABM_TIERS = ['tier_1', 'tier_2', 'tier_3'];

const isId = (value) => typeof value === 'string' && UUID.test(value);

const optionalText = (value, max, label) => {
  if (value === '' || value === null || value === undefined) return null;
  if (typeof value !== 'string' || value.length > max) throw new Error(`${label} is too long`);
  return value;
};

// Only the fields that were sent, so a partial PUT can't wipe the rest of a row
const pick = (body, fields) => Object.fromEntries(
  Object.entries(fields)
    .filter(([field]) => body[field] !== undefined)
    .map(([field, parse]) => [field, parse(body[field])])
);

const parseRole = (value) => {
  if (!STAKEHOLDER_ROLES.includes(value)) throw new Error(`Choose a role: ${STAKEHOLDER_ROLES.join(', ')}`);
  return value;
};

const parseSupportLevel = (value) => {
  const parsed = Number(value);
  if (!Number.isInteger(parsed) || parsed < SUPPORT_MIN || parsed > SUPPORT_MAX) {
    throw new Error(`Support level must be a whole number from ${SUPPORT_MIN} to ${SUPPORT_MAX}`);
  }
  return parsed;
};

const parseContactId = (value) => {
  if (!isId(value)) throw new Error('Choose a contact');
  return value;
};

// contact_id and deal_id are set once, on create; role/support_level/notes may be edited later.
const stakeholderCreateFields = (body) => ({
  contact_id: parseContactId(body.contact_id),
  ...pick(body, {
    role: parseRole,
    support_level: parseSupportLevel,
    notes: (value) => optionalText(value, 2000, 'Notes')
  })
});

const stakeholderUpdateFields = (body) => pick(body, {
  role: parseRole,
  support_level: parseSupportLevel,
  notes: (value) => optionalText(value, 2000, 'Notes')
});

const requireName = (value, max, label) => {
  const name = typeof value === 'string' ? value.trim() : '';
  if (!name || name.length > max) throw new Error(`${label} must be 1-${max} characters`);
  return name;
};

const abmListCreateFields = (body) => ({
  name: requireName(body.name, 120, 'Name'),
  ...pick(body, { goal: (value) => optionalText(value, 1000, 'Goal') })
});

const abmListUpdateFields = (body) => pick(body, {
  name: (value) => requireName(value, 120, 'Name'),
  goal: (value) => optionalText(value, 1000, 'Goal')
});

const parseTier = (value) => {
  if (!ABM_TIERS.includes(value)) throw new Error(`Choose a tier: ${ABM_TIERS.join(', ')}`);
  return value;
};

const abmAccountFields = (body) => ({
  company_id: isId(body.company_id) ? body.company_id : (() => { throw new Error('Choose a company'); })(),
  tier: body.tier === undefined ? 'tier_2' : parseTier(body.tier)
});

const abmAccountTierFields = (body) => ({ tier: parseTier(body.tier) });

// A campaign's abm_list_id: null clears it, otherwise it must look like a list id. Whether the
// id actually belongs to this tenant is left to the foreign key + RLS on the write itself.
const parseAbmListId = (value) => {
  if (value === '' || value === null) return null;
  if (!isId(value)) throw new Error('abm_list_id must be a list id');
  return value;
};

// Per-account engagement rollup for one campaign, against a curated ABM account list.
//   accounts: [{ company_id, company_name, tier }]            -- crm.abm_list_accounts joined to companies
//   contacts: [{ id, company_id }]                             -- crm.contacts for those companies
//   sends:    [{ contact_id, opened_at, clicked_at, opens, clicks }] -- marketing.sends for one campaign_id
// "Engaged" means any recorded open or click signal exists for that send; nothing here infers or
// scores interest -- it only counts signals that are already on the row.
const hasEngagementSignal = (send) => Boolean(
  send.opened_at || send.clicked_at || (send.opens || 0) > 0 || (send.clicks || 0) > 0
);

const buildAccountEngagementRollup = (accounts, contacts, sends) => {
  const contactIdsByCompany = new Map();
  for (const contact of contacts) {
    if (!contact.company_id) continue;
    if (!contactIdsByCompany.has(contact.company_id)) contactIdsByCompany.set(contact.company_id, new Set());
    contactIdsByCompany.get(contact.company_id).add(contact.id);
  }

  const sentContactIds = new Set();
  const engagedContactIds = new Set();
  for (const send of sends) {
    if (!send.contact_id) continue;
    sentContactIds.add(send.contact_id);
    if (hasEngagementSignal(send)) engagedContactIds.add(send.contact_id);
  }

  return accounts.map((account) => {
    const contactIds = contactIdsByCompany.get(account.company_id) || new Set();
    let sentCount = 0;
    let engagedCount = 0;
    for (const contactId of contactIds) {
      if (sentContactIds.has(contactId)) sentCount += 1;
      if (engagedContactIds.has(contactId)) engagedCount += 1;
    }
    return {
      company_id: account.company_id,
      company_name: account.company_name ?? null,
      tier: account.tier,
      contact_count: contactIds.size,
      sent_count: sentCount,
      engaged_count: engagedCount
    };
  });
};

module.exports = {
  STAKEHOLDER_ROLES,
  SUPPORT_MIN,
  SUPPORT_MAX,
  ABM_TIERS,
  stakeholderCreateFields,
  stakeholderUpdateFields,
  abmListCreateFields,
  abmListUpdateFields,
  abmAccountFields,
  abmAccountTierFields,
  parseAbmListId,
  buildAccountEngagementRollup
};
