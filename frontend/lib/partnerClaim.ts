import { rpc } from './db';
import { refForNewCompany } from './partnerRef';
import { getSupabase } from './supabase';

// The partner's code for a company being made on this page, or null
export async function partnerCode(): Promise<string | null> {
  const { data } = await getSupabase().auth.getSession();
  return refForNewCompany(window.location.search, data.session?.user.user_metadata);
}

// Credits the partner with a company just created. Answers false, without an error, for a code that is unknown or no longer
// in use. Tried twice, because a missed credit is money the partner never gets. The code kept with the account is then
// used up, so a company this person adds later is not the partner's.
export async function creditPartner(tenant: string, code: string): Promise<void> {
  const claim = () => rpc('distribution', 'claim_referral', { p_tenant: tenant, p_code: code }, false);
  await claim().catch(claim);
  await getSupabase().auth.updateUser({ data: { partner_ref: null } }).catch(() => undefined);
}
