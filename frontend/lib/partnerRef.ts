// A partner's link is /p/<code>. The code has to survive sign-up: it goes in the address, and in the new account's
// details too, because the confirmation email may be opened on another device. Migration 6995 credits the partner.
const CODE = /^[a-z0-9]{8}$/;

export function refCode(value: unknown): string | null {
  const code = typeof value === 'string' ? value.trim().toLowerCase() : '';
  return CODE.test(code) ? code : null;
}

const withRef = (path: string, code: string | null) => (code ? `${path}${path.includes('?') ? '&' : '?'}ref=${code}` : path);

export const signUpPath = (value: unknown) => withRef('/login?mode=signup', refCode(value));
export const fullSetupPath = (value: unknown) => withRef('/onboarding', refCode(value));
export const startPath = (value: unknown, audit = false) => withRef(audit ? '/start?audit=1' : '/start', refCode(value));

// The address wins. The one kept with the account is only for a person's first company, not one they add later.
export function refForNewCompany(search: string, account: Record<string, unknown> | null | undefined): string | null {
  const query = new URLSearchParams(search);
  return refCode(query.get('ref')) || (query.get('new') === '1' ? null : refCode(account?.partner_ref));
}
