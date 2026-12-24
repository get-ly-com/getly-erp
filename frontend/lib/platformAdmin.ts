import type { Needs } from './adminTeam';

// Plain rules shared by the platform admin screens. No network here, so they can be tested on their own.

// The pages in the platform admin menu. Every path must be a real file under pages/ (tests/platform-admin checks).
// needs: the part of the admin panel a role must cover to open the page (lib/adminTeam); 'owner' is owners only.
// changes: what it must cover to use the buttons there, when that is something else.
export const PLATFORM_SECTIONS: { name: string; path: string; needs: Needs; changes?: Needs }[] = [
  { name: 'Overview', path: '/dashboard/platform', needs: 'overview' },
  { name: 'Approvals', path: '/dashboard/platform/approvals', needs: 'owner' },
  { name: 'Ask', path: '/dashboard/platform/ask', needs: 'owner' },
  { name: 'Instructions', path: '/dashboard/platform/instructions', needs: 'owner' },
  { name: 'Customer health', path: '/dashboard/platform/health', needs: 'companies', changes: 'owner' },
  { name: 'Money', path: '/dashboard/platform/money', needs: 'money' },
  { name: 'Trends', path: '/dashboard/platform/trends', needs: 'owner' },
  { name: 'Company lifecycle', path: '/dashboard/platform/lifecycle', needs: 'companies', changes: 'owner' },
  { name: 'Space and setup', path: '/dashboard/platform/setup', needs: 'owner' },
  { name: 'Features', path: '/dashboard/platform/features', needs: 'technical' },
  { name: 'Add-ons', path: '/dashboard/platform/add-ons', needs: 'owner' },
  { name: 'Company API', path: '/dashboard/platform/company-api', needs: 'owner' },
  { name: 'Practice copies', path: '/dashboard/platform/sandboxes', needs: 'technical' },
  { name: 'Distribution', path: '/dashboard/platform/distribution', needs: 'owner' },
  { name: 'Screen audit', path: '/dashboard/platform/screen-audit', needs: 'technical' },
  { name: 'Problems', path: '/dashboard/platform/problems', needs: 'technical' },
  { name: 'AI stop', path: '/dashboard/platform/ai-stop', needs: 'owner' },
  { name: 'Books check', path: '/dashboard/platform/books-check', needs: 'technical' },
  { name: 'File scanner', path: '/dashboard/platform/file-scanner', needs: 'owner' },
  { name: 'Abuse Shield', path: '/dashboard/platform/abuse-shield', needs: 'technical' },
  { name: 'Visitor blocking', path: '/dashboard/platform/visitor-blocking', needs: 'technical' },
  { name: 'SSO setup', path: '/dashboard/platform/sso-setup', needs: 'owner' }
];

// Where the two-step sign-in page sends the admin back to. Only a path inside this app is ever passed on.
export function twoStepLink(path: string): string {
  const safe = path.startsWith('/') && !path.startsWith('//') && !path.includes('\\') ? path : '/dashboard/platform';
  return `/mfa?next=${encodeURIComponent(safe)}&reason=required`;
}

// ?tab=audit opens that tab; anything unknown opens the first one
export const tabFrom = <T extends string>(value: unknown, tabs: readonly T[]): T =>
  tabs.includes(value as T) ? value as T : tabs[0];

// Live = real customers. Test = our own demo, practice and seed companies.
export type Env = 'live' | 'test';

export const usd = (n: number | null | undefined) => {
  const v = Number(n || 0);
  return v.toLocaleString(undefined, { style: 'currency', currency: 'USD', minimumFractionDigits: 2, maximumFractionDigits: Math.abs(v) < 1 && v !== 0 ? 4 : 2 });
};
export const num = (n: number | null | undefined) => Number(n || 0).toLocaleString();

// ------------------------------------------------------------------ Looking inside a company
export type SupportStatus = 'pending' | 'approved' | 'denied' | 'cancelled' | 'used' | 'expired';

export const SUPPORT_MINUTES = { min: 5, max: 60, usual: 30 };

// The same limits the database checks, so the person hears about a problem before sending
export function supportProblems(v: { reason: string; minutes: string }): Record<string, string> | null {
  const minutes = Number(v.minutes);
  const problems: Record<string, string> = {
    ...(v.reason.trim().length < 5 ? { reason: 'Say why in a few words. The company reads this.' } : {}),
    ...(!v.minutes.trim() || !Number.isInteger(minutes) || minutes < SUPPORT_MINUTES.min || minutes > SUPPORT_MINUTES.max
      ? { minutes: `Enter a whole number from ${SUPPORT_MINUTES.min} to ${SUPPORT_MINUTES.max}.` } : {})
  };
  return Object.keys(problems).length ? problems : null;
}

export const isOpenRequest = (r: { status: SupportStatus }) => r.status === 'pending' || r.status === 'approved';

// Open requests first (they need something doing), then the latest few that are finished
export function sortRequests<T extends { status: SupportStatus }>(rows: T[], keepPast = 5): T[] {
  return [...rows.filter(isOpenRequest), ...rows.filter((r) => !isOpenRequest(r)).slice(0, keepPast)];
}

export const ADMIN_SUPPORT_LABEL: Record<SupportStatus, { text: string; badge: string }> = {
  pending: { text: 'waiting for the company', badge: 'pending' },
  approved: { text: 'approved', badge: 'approved' },
  denied: { text: 'refused', badge: 'rejected' },
  cancelled: { text: 'cancelled', badge: '' },
  used: { text: 'used', badge: '' },
  expired: { text: 'expired', badge: '' }
};

export const COMPANY_SUPPORT_LABEL: Record<SupportStatus, string> = {
  pending: 'waiting for you', approved: 'approved, not opened yet', denied: 'refused',
  cancelled: 'cancelled by ErpJoy', used: 'approved and opened', expired: 'expired, never opened'
};
