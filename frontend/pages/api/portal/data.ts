import type { NextApiRequest, NextApiResponse } from 'next';
import { noStore, portalSession, serverRpc, setPortalCookie } from '@/lib/serverRpc';

// What the signed-in customer or supplier can see. The database finds the person from the
// session and only ever returns their own records.
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DAY = /^\d{4}-\d{2}-\d{2}$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'GET') {
    res.setHeader('Allow', 'GET');
    return res.status(405).end();
  }
  const session = portalSession(req);
  if (!session) return res.status(401).json({ error: 'Please sign in again' });
  const what = String(req.query.what || '');
  const day = (value: unknown) => (typeof value === 'string' && DAY.test(value) ? value : null);

  let result;
  if (what === 'look') result = await serverRpc('portal_look', { p_session: session });
  else if (what === 'invoices') result = await serverRpc('portal_invoices', { p_session: session });
  else if (what === 'invoice') {
    const id = String(req.query.id || '');
    if (!UUID.test(id)) return res.status(404).json({ error: 'Invoice not found' });
    result = await serverRpc('portal_invoice', { p_session: session, p_id: id });
  } else if (what === 'statement') result = await serverRpc('portal_statement', { p_session: session, p_from: day(req.query.from), p_to: day(req.query.to) });
  else if (what === 'payments') result = await serverRpc('portal_payments', { p_session: session });
  else if (what === 'tickets') result = await serverRpc('portal_tickets', { p_session: session });
  else if (what === 'secure') result = await serverRpc('portal_secure', { p_session: session });
  else if (what === 'orders') result = await serverRpc('portal_orders', { p_session: session });
  else if (what === 'bookings') result = await serverRpc('portal_bookings', { p_session: session });
  else if (what === 'rfqs') result = await serverRpc('portal_rfqs', { p_session: session });
  else if (what === 'quotes') result = await serverRpc('portal_quotes', { p_session: session });
  else if (what === 'supplier') result = await serverRpc('portal_supplier', { p_session: session });
  else if (what === 'deliveries') result = await serverRpc('portal_supplier_deliveries', { p_session: session });
  else if (what === 'sheets') result = await serverRpc('portal_sheets', { p_session: session });
  else if (what === 'sheet') {
    const id = String(req.query.id || '');
    if (!UUID.test(id)) return res.status(404).json({ error: 'Spreadsheet not found' });
    result = await serverRpc('portal_sheet', { p_session: session, p_id: id });
  } else if (what === 'help') result = await serverRpc('portal_help', { p_session: session, p_search: String(req.query.q || '').slice(0, 100) || null });
  else if (what === 'help_article') {
    const id = String(req.query.id || '');
    if (!UUID.test(id)) return res.status(404).json({ error: 'This article is no longer here' });
    result = await serverRpc('portal_help_article', { p_session: session, p_id: id });
  } else if (what === 'questions') result = await serverRpc('portal_questions', { p_session: session });
  else if (what === 'feedback') result = await serverRpc('portal_feedback', { p_session: session });
  else if (what === 'onboarding') result = await serverRpc('portal_onboarding', { p_session: session });
  else return res.status(404).json({ error: 'Not found' });

  if (!result.ok) {
    if (result.status === 401) setPortalCookie(res, '', 0);
    return res.status(result.status).json({ error: result.error });
  }
  return res.status(200).json(result.data);
}
