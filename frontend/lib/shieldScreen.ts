// Visitor blocking screens (migration 8800): types, wording and calls shared by the platform and company pages.
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import { BlockKind, RuleKind, ShieldConfig, Visit, compile, decide } from '@/lib/shield';

export type Scope = 'platform' | 'company';
export type Rule = {
  id: string; kind: RuleKind; value: string; name: string | null; covers_you: boolean; redirect_url: string | null; note: string | null; active: boolean;
  expires_at: string | null; expired: boolean; created_at: string; by: string | null;
};
export type Settings = Pick<ShieldConfig, 'enabled' | 'country_mode' | 'pages'> & { redirect_url: string | null; site_key: string | null; domains: string[] };
export type Count = { name: string; hits: number };
export type Hit = {
  id: number; ip: string; kind: RuleKind; value: string; country: string | null; browser: string | null; os: string | null;
  referrer: string | null; path: string | null; hits: number; last_at: string;
};
export type Stats = {
  today: number; total: number; addresses: number; by_day: { day: string; hits: number }[];
  by_kind: Count[]; by_country: Count[]; top_ips: Count[]; recent: Hit[];
};
export type Overview = { settings: Settings; rules: Rule[]; stats: Stats };
export type NewRules = { kind: RuleKind; values: string[]; redirect?: string; note?: string; days?: number | null };
export type Lookup = {
  ip: string; network: { asn: number; holder: string } | null; lists: { name: string; listed: boolean | null }[];
  whois: { name: string | null; owner: string | null; country: string | null; abuse_email: string | null; range: string | null; registered: string | null } | null;
};

export const KIND_LABEL: Record<RuleKind, string> = {
  ip: 'Address', range: 'Address range', country: 'Country', browser: 'Browser', os: 'Operating system', isp: 'Internet provider',
  referrer: 'Came from website', allow: 'Always allowed'
};
export const BLOCK_KINDS: BlockKind[] = ['ip', 'range', 'browser', 'os', 'isp', 'referrer'];

const names = typeof Intl !== 'undefined' && 'DisplayNames' in Intl ? new Intl.DisplayNames(['en'], { type: 'region' }) : null;
export const countryName = (code: string) => { try { return names?.of(code) || code; } catch { return code; } };
const CODES = ('AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS BT BW BY BZ CA CC CD CF CG CH CI CK '
  + 'CL CM CN CO CR CU CV CW CX CY CZ DE DJ DK DM DO DZ EC EE EG EH ER ES ET FI FJ FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GT GU GW '
  + 'GY HK HN HR HT HU ID IE IL IM IN IO IQ IR IS IT JE JM JO JP KE KG KH KI KM KN KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF '
  + 'MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM PR PS PT PW PY QA RE RO '
  + 'RS RU RW SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ TC TD TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG US UY UZ VA VC VE '
  + 'VG VI VN VU WF WS XK YE YT ZA ZM ZW').split(' ');
export const COUNTRIES = CODES.map((code) => ({ code, name: countryName(code) })).sort((a, b) => a.name.localeCompare(b.name));

export const ruleText = (kind: RuleKind, value: string, name?: string | null) =>
  (kind === 'country' ? countryName(value) : kind === 'isp' && name ? `${name} (${value})` : value);

// The company is added by rpc(); the platform is the same functions with no company
export const shieldCall = <T,>(scope: Scope, name: string, params: Record<string, unknown> = {}) =>
  (scope === 'platform' ? rpc<T>('grc', name, { p_tenant: null, ...params }, false) : rpc<T>('grc', name, params));

export async function shieldTool<T>(scope: Scope, body: Record<string, unknown>): Promise<T> {
  const { data } = await getSupabase().auth.getSession();
  const res = await fetch('/api/security/shield-tools', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
    body: JSON.stringify({ tenant: scope === 'platform' ? null : await currentTenantId(), ...body })
  });
  const answer = await res.json().catch(() => null);
  if (!res.ok) throw new Error(answer?.error || 'That didn’t work. Please try again.');
  return answer as T;
}

export type RuleCheck = Pick<Rule, 'kind' | 'value' | 'active' | 'expired' | 'expires_at' | 'covers_you'>;

// Would these rules stop the person editing them? The server says whether a provider's ranges cover them.
// An allow rule with an end date doesn't count as protection, because the lock-out would come when it ends.
export function stopsMe(settings: Settings, rules: RuleCheck[], me: Visit | null) {
  if (!me) return null;
  const live = rules.filter((r) => r.active && !r.expired && !(r.kind === 'allow' && r.expires_at));
  const networks = Object.fromEntries(live.filter((r) => r.kind === 'isp').map((r) => [r.value, { holder: '', refreshed_at: '', ranges: r.covers_you ? [me.ip] : [] }]));
  return decide(compile({ enabled: settings.enabled, country_mode: settings.country_mode, networks, rules: live.map(({ kind, value }) => ({ kind, value })) }),
    { ...me, referrer: '' });
}
