import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, tokenOf, userClient } from '@/lib/serverDb';

// Which of ErpJoy's own platform keys are set on this server, for the Go-live checklist. Platform admins only.
// Returns names and true/false, never a value or any part of one.

const KEYS: [string[], string][] = [
  [['PLAID_CLIENT_ID', 'PLAID_SECRET'], 'Bank feeds: Plaid (US, Canada)'],
  [['GOCARDLESS_SECRET_ID', 'GOCARDLESS_SECRET_KEY'], 'Bank feeds: GoCardless (UK, Europe)'],
  [['SALTEDGE_APP_ID', 'SALTEDGE_SECRET'], 'Bank feeds: Salt Edge (worldwide)'],
  [['LEAN_CLIENT_ID', 'LEAN_CLIENT_SECRET'], 'Bank feeds: Lean (Gulf)'],
  [['STRIPE_SECRET_KEY'], 'ErpJoy billing: Stripe'],
  [['RESEND_API_KEY'], 'Email sending: Resend'],
  [['ANTHROPIC_API_KEY'], 'AI features: Anthropic'],
  [['EINVOICE_SERVER_KEY'], 'Scheduled jobs wake-up key'],
  [['SERVER_KEY_EINVOICE'], 'Server key: e-invoicing'],
  [['SERVER_KEY_MESSAGING'], 'Server key: email, SMS, WhatsApp, ads'],
  [['SERVER_KEY_AUTOMATIONS'], 'Server key: morning brief, reports, social, Slack'],
  [['SERVER_KEY_PAYMENTS'], 'Server key: payments, cards, mobile money'],
  [['SERVER_KEY_LOGISTICS'], 'Server key: couriers'],
  [['SERVER_KEY_DISCOVERY'], 'Server key: Discovery'],
  [['SERVER_KEY_DOCS'], 'Server key: e-signatures'],
  [['SERVER_KEY_GUARD'], 'Server key: on-premise guard'],
  [['SERVER_KEY_BACKUPS'], 'Server key: company backups'],
  [['WHATSAPP_TOKEN', 'WHATSAPP_PHONE_NUMBER_ID'], 'WhatsApp messages'],
  [['FIREBASE_SERVICE_ACCOUNT'], 'Phone app push: Android (Firebase)'],
  [['APNS_KEY_P8', 'APNS_KEY_ID', 'APNS_TEAM_ID'], 'Phone app push: iPhone (APNs)']
];

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  try {
    if (req.method !== 'GET') throw new RouteError('Use GET', 405);
    const token = tokenOf(req);
    if (!token) throw new RouteError('Sign in first', 401);
    const { data: isAdmin } = await userClient(token).rpc('am_platform_admin');
    if (isAdmin !== true) throw new RouteError('Platform admins only', 403);
    const keys = KEYS.map(([names, what]) => ({ name: names.join(' + '), what, set: names.every((n) => Boolean(process.env[n]?.trim())) }));
    res.status(200).json({ keys });
  } catch (err: any) {
    res.status(err instanceof RouteError ? (err as any).status || 400 : 500).json({ error: err?.message || 'Failed' });
  }
}
