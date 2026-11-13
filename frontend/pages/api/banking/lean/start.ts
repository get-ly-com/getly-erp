import type { NextApiRequest, NextApiResponse } from 'next';
import { limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { acall, lean, leanAppToken, leanSandbox, leanToken, requireManager } from '@/lib/lean';

// POST /api/banking/lean/start  { tenant }
// Makes sure the company has a Lean customer, then returns what the browser needs to open Lean's
// own connect screen: the app token, the customer id and a short-lived customer-scoped token.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    limit(`lean:${subOf(token) || token.slice(-16)}`, 10);
    const overview = await acall<any>(db, 'feed_overview', { p_tenant: tenant });
    requireManager(overview);

    let customerId: string = overview.customer_id;
    if (!customerId) {
      const created = await lean<any>('/customers/v1', { method: 'POST', body: { app_user_id: `getly-tenant:${tenant}` } });
      customerId = String(created?.customer_id || '');
      if (!customerId) throw new Error('Lean returned no customer id');
      await acall(db, 'set_feed_customer', { p_tenant: tenant, p_customer: customerId });
    }

    res.status(200).json({
      app_token: leanAppToken(),
      customer_id: customerId,
      access_token: await leanToken(`customer.${customerId}`),
      sandbox: leanSandbox()
    });
  } catch (err) {
    sendError(res, err);
  }
}
