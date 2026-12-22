// Lead checks: open leads nobody can reach, nobody owns, or that look like another open lead.
// Rules only, worked out from the loaded list. The duplicate rules are the same ones crm.duplicates uses
// (migration 017), so a lead flagged here can be merged on the CRM Duplicates page. That page lists 50 groups at a
// time, so with more than that some only show up there once others are merged.

export type CheckKind = 'unreachable' | 'no_owner' | 'duplicate' | 'no_email' | 'no_phone';
export type LeadIssue = { kind: CheckKind; label: string; detail: string };
export type CheckableLead = {
  id: string; name: string; status: string; email?: string | null; phone?: string | null;
  company_name?: string | null; owner_id?: string | null;
};
export type LeadChecks = Map<string, LeadIssue[]>;

const MIN_PHONE_DIGITS = 7;
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const SERIOUS: CheckKind[] = ['unreachable', 'no_owner', 'duplicate'];

export const CHECK_OPTIONS: { value: 'any' | CheckKind; label: string }[] = [
  { value: 'any', label: 'Needs fixing' },
  { value: 'unreachable', label: 'No email or phone' },
  { value: 'no_owner', label: 'No owner' },
  { value: 'duplicate', label: 'Possible duplicate' },
  { value: 'no_email', label: 'Missing email' },
  { value: 'no_phone', label: 'Missing phone' }
];

export const isSerious = (issue: LeadIssue) => SERIOUS.includes(issue.kind);

const isOpen = (lead: CheckableLead) => lead.status === 'new' || lead.status === 'working';
const clean = (value?: string | null) => (value || '').trim().toLowerCase();
const digits = (value?: string | null) => (value || '').replace(/[^0-9]/g, '');
// Matching keeps to 0-9 like crm.digits; a number typed in other digits (such as Arabic) can still be called
const canCall = (lead: CheckableLead) => (lead.phone || '').replace(/\P{Nd}/gu, '').length >= MIN_PHONE_DIGITS;

// Strongest reason first
const matchKeys = (lead: CheckableLead): [reason: string, key: string][] => [
  ...(clean(lead.email) ? [['Same email', `email:${clean(lead.email)}`] as [string, string]] : []),
  ...(digits(lead.phone).length >= MIN_PHONE_DIGITS ? [['Same phone', `phone:${digits(lead.phone)}`] as [string, string]] : []),
  ['Same name', `name:${clean(lead.name)}|${clean(lead.company_name)}`]
];

const groupByKey = (leads: CheckableLead[]) => {
  const groups = new Map<string, CheckableLead[]>();
  for (const lead of leads) {
    for (const [, key] of matchKeys(lead)) {
      const group = groups.get(key);
      if (group) group.push(lead);
      else groups.set(key, [lead]);
    }
  }
  return groups;
};

const duplicateIssue = (lead: CheckableLead, groups: Map<string, CheckableLead[]>): LeadIssue[] => {
  const match = matchKeys(lead).find(([, key]) => groups.get(key)!.length > 1);
  if (!match) return [];
  const group = groups.get(match[1])!;
  const other = group.find(({ id }) => id !== lead.id)!;
  const more = group.length - 2;
  return [{ kind: 'duplicate', label: 'Possible duplicate', detail: `${match[0]} as ${other.name}${more > 0 ? ` and ${more} more` : ''}` }];
};

const contactIssue = (lead: CheckableLead): LeadIssue[] => {
  const email = EMAIL.test(clean(lead.email));
  const phone = canCall(lead);
  if (!email && !phone) return [{ kind: 'unreachable', label: 'No email or phone', detail: 'Nobody can contact this lead yet' }];
  if (!email) return [{ kind: 'no_email', label: 'Missing email', detail: 'No usable email address' }];
  if (!phone) return [{ kind: 'no_phone', label: 'Missing phone', detail: 'No usable phone number' }];
  return [];
};

// hasTeam: a company of one has nobody else to assign leads to, so a missing owner isn't a problem there
export const checkLeads = (leads: CheckableLead[], hasTeam: boolean): LeadChecks => {
  const open = leads.filter(isOpen);
  const groups = groupByKey(open);
  return new Map(open.map((lead) => [lead.id, [
    ...contactIssue(lead),
    ...(hasTeam && !lead.owner_id ? [{ kind: 'no_owner' as const, label: 'No owner', detail: 'Nobody is responsible for this lead' }] : []),
    ...duplicateIssue(lead, groups)
  ]]));
};

export const matchesCheck = (issues: LeadIssue[] | undefined, check?: string) => {
  if (!check) return true;
  return (issues || []).some((issue) => {
    if (check === 'any') return isSerious(issue);
    if (issue.kind === 'unreachable' && (check === 'no_email' || check === 'no_phone')) return true;
    return issue.kind === check;
  });
};

export const summarise = (checks: LeadChecks) => {
  const all = [...checks.values()];
  const count = (check: string) => all.filter((issues) => matchesCheck(issues, check)).length;
  return { total: count('any'), unreachable: count('unreachable'), no_owner: count('no_owner'), duplicate: count('duplicate') };
};
