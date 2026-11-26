import type { NextApiRequest, NextApiResponse } from 'next';
import { serviceClient } from '@/lib/zatca/server';
import { callerAllowed, mmSrv, parseC2B, validToken } from '@/lib/mobileMoneyFeed';

// Safaricom Daraja C2B callbacks for one company's paybill or till (POST, JSON, unsigned).
//   validate: only called if Safaricom switched on external validation for the shortcode. We accept
//             unless the company chose to turn away account numbers that match nothing.
//   confirm:  the payment went through. Recorded once (the transaction id is the key) as a bank feed
//             line, then matched to the invoice whose number was typed as the account number.
// The 64-hex token in the address is the gate. Unknown tokens get the same calm answer as known ones.

const ACCEPT = { ResultCode: '0', ResultDesc: 'Accepted' };

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  const { token, step } = req.query;
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  if (!validToken(token) || (step !== 'confirm' && step !== 'validate')) return res.status(404).json({ error: 'Not found' });
  if (!callerAllowed(req, 'mpesa')) return res.status(403).json({ error: 'Not allowed' });
  const body = typeof req.body === 'object' && req.body ? req.body : {};
  const p = parseC2B(body);
  const db = serviceClient();

  try {
    if (step === 'validate') {
      const v = await mmSrv(db, 'mm_srv_validate', { p_token: token, p_data: p });
      if (v?.known && !v.accept) return res.status(200).json({ ResultCode: 'C2B00012', ResultDesc: 'Rejected' });
      return res.status(200).json(ACCEPT);
    }
    if (!p.external_id || !p.amount) return res.status(200).json(ACCEPT);
    const r = await mmSrv(db, 'mm_srv_record', { p_token: token, p_data: p });
    if (r?.outcome === 'error') console.error('mobile money: payment not recorded', p.external_id, r.detail);
    return res.status(200).json(ACCEPT);
  } catch (err: any) {
    console.error('mobile money callback failed', err?.message || err);
    // A 500 makes Safaricom try again later; repeats are safe because the transaction id is kept
    return res.status(500).json({ ResultCode: '1', ResultDesc: 'Try again' });
  }
}
