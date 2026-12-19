// Shared helpers for the registry sources.
export const UA = 'ErpJoy Discovery support@erpjoy.com';
export const TIMEOUT = 20000;
// Investment vehicles and shells: never buyers of business software
export const NOT_A_BUSINESS = /\b(fund|funds|trust|spv|nominee|nominees|pension|foundation|feeder|master fund|co-?invest|carry|gp\b|l\.?p\.?$|lp\b|limited partnership|holdings? (ltd|limited|llc|inc|gmbh|ag|sa|sas|as|oy|ab|bv)\b|investments? (ltd|limited|llc|inc|lp)\b|capital (partners|fund|lp)|reit|securiti[sz]ation|dormant|designated activity company|ministry|church|asociaci[oó]n|association|cooperativa|fundaci[oó]n|warehouse \d)\b/i;

const NAME_TO_ISO: Record<string, string> = {
  'united arab emirates': 'AE', uae: 'AE', emirates: 'AE', dubai: 'AE', 'saudi arabia': 'SA', ksa: 'SA', saudi: 'SA',
  pakistan: 'PK', finland: 'FI', latvia: 'LV', colombia: 'CO', switzerland: 'CH', 'united kingdom': 'GB', uk: 'GB', 'great britain': 'GB', england: 'GB', britain: 'GB',
  'united states': 'US', usa: 'US', us: 'US', norway: 'NO', qatar: 'QA', oman: 'OM', bahrain: 'BH', kuwait: 'KW',
  egypt: 'EG', india: 'IN', ireland: 'IE', germany: 'DE', france: 'FR', netherlands: 'NL', singapore: 'SG',
  canada: 'CA', australia: 'AU', 'south africa': 'ZA', nigeria: 'NG', kenya: 'KE', turkey: 'TR', jordan: 'JO'
};

export const toIso = (raw: string) => {
  const v = raw.trim();
  if (/^[A-Za-z]{2}$/.test(v)) return v.toUpperCase() === 'UK' ? 'GB' : v.toUpperCase();
  return NAME_TO_ISO[v.toLowerCase()] || '';
};

export async function getJson(url: string, headers: Record<string, string> = {}) {
  const response = await fetch(url, { headers: { 'User-Agent': UA, Accept: 'application/json', ...headers }, signal: AbortSignal.timeout(TIMEOUT) });
  if (!response.ok) throw new Error(`${new URL(url).hostname} answered ${response.status}`);
  return response.json();
}

export const day = (s: unknown) => String(s || '').slice(0, 10);
export const site = (s: unknown) => {
  const v = String(s || '').trim();
  if (!v) return '';
  return /^https?:\/\//i.test(v) ? v : `https://${v}`;
};

// CKAN open-data portals (Ireland, Latvia, ...) answer a read-only SQL query
export async function ckanSql(base: string, sql: string): Promise<any[]> {
  const json: any = await getJson(`${base}/api/3/action/datastore_search_sql?sql=${encodeURIComponent(sql)}`);
  return json?.result?.records || [];
}
