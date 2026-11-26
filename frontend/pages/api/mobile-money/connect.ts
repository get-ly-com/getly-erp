import type { NextApiRequest, NextApiResponse } from 'next';
import { appOrigin } from '@/lib/serverDb';
import { handle, HttpError, isUuid, requireUser } from '@/lib/zatca/server';
import { mmSrv, momoCheckKeys, momoProvisionSandbox } from '@/lib/mobileMoneyFeed';

// Saves an M-Pesa (Daraja) or MTN MoMo connection. Keys go browser -> this route -> Vault and are
// never sent back. Owners and admins only (checked in accounting.mm_srv_save). For a MoMo sandbox
// connection only the subscription key is needed: the API user and key are made here.

const str = (v: unknown, max = 200) => (typeof v === 'string' ? v.trim().slice(0, max) : '');

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const b = req.body || {};
  if (!isUuid(b.tenant)) throw new HttpError(400, 'Choose a company');
  if (b.provider !== 'mpesa' && b.provider !== 'momo') throw new HttpError(400, 'Choose M-Pesa or MTN MoMo');
  const mode = b.mode === 'live' ? 'live' : 'test';
  const db = await requireUser(req);
  if (str(b.base_url) && !/^https:\/\/[a-z0-9.-]+\.mtn\.com(\/[\w\-./]*)?$/i.test(str(b.base_url))) throw new HttpError(400, 'The MoMo address must be an https address on mtn.com');

  const data: Record<string, unknown> = {
    id: isUuid(b.id) ? b.id : null, provider: b.provider, mode,
    account_id: isUuid(b.account_id) ? b.account_id : null, create_account: b.create_account === true
  };
  const secret: Record<string, string> = {};

  if (b.provider === 'mpesa') {
    Object.assign(data, { shortcode: str(b.shortcode, 12), shortcode_kind: b.shortcode_kind === 'till' ? 'till' : 'paybill',
      use_shop_keys: b.use_shop_keys === true, consumer_key: str(b.consumer_key) });
    if (str(b.consumer_secret)) secret.consumer_secret = str(b.consumer_secret);
  } else {
    let apiUser = str(b.api_user, 36);
    let apiKey = str(b.api_key);
    const subKey = str(b.subscription_key);
    if (mode === 'test' && subKey && !apiUser) {
      const made = await momoProvisionSandbox(subKey, new URL(appOrigin(req)).host);
      apiUser = made.api_user; apiKey = made.api_key;
    }
    const config = { api_user: apiUser || undefined, currency: str(b.currency, 3).toUpperCase() || (mode === 'test' ? 'EUR' : ''),
      target_environment: str(b.target_environment, 40) || (mode === 'test' ? 'sandbox' : ''), base_url: str(b.base_url) || undefined };
    // New keys are tried before they are saved
    if (subKey && apiKey && apiUser) await momoCheckKeys(mode, config, { subscription_key: subKey, api_key: apiKey });
    Object.assign(data, config);
    if (subKey) secret.subscription_key = subKey;
    if (apiKey) secret.api_key = apiKey;
  }

  const saved = await mmSrv(db, 'mm_srv_save', { p_tenant: b.tenant, p_data: data, p_secret: secret });
  res.json({ connection: saved });
});
