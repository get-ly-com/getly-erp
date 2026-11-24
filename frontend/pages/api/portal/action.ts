import type { NextApiRequest, NextApiResponse } from 'next';
import { noStore, portalSession, sameOrigin, serverRpc } from '@/lib/serverRpc';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Changes a portal user can make: raise a support request, answer a quote (customers),
// confirm an order or update their details (suppliers)
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).end();
  }
  if (!sameOrigin(req)) return res.status(403).json({ error: 'Not allowed' });
  const session = portalSession(req);
  if (!session) return res.status(401).json({ error: 'Please sign in again' });
  const body = req.body || {};
  const text = (value: unknown, max: number) => (typeof value === 'string' ? value.slice(0, max) : '');

  let result;
  if (body.action === 'ticket') {
    result = await serverRpc('portal_raise_ticket', { p_session: session, p_subject: text(body.subject, 200), p_description: text(body.description, 4000) });
  } else if (body.action === 'vendor') {
    result = await serverRpc('portal_update_vendor', {
      p_session: session,
      p_data: { email: text(body.email, 254), phone: text(body.phone, 40), address: text(body.address, 500) }
    });
  } else if (body.action === 'quote') {
    // Customers: accept or decline one of their own sent quotes
    if (!UUID.test(String(body.id || '')) || typeof body.accept !== 'boolean') return res.status(400).json({ error: 'Quote not found' });
    result = await serverRpc('portal_quote_decide', { p_session: session, p_quote: body.id, p_accept: body.accept, p_note: text(body.note, 1000) });
  } else if (body.action === 'po_confirm') {
    // Suppliers: confirm an approved order and the day they'll deliver
    if (!UUID.test(String(body.id || ''))) return res.status(400).json({ error: 'Order not found' });
    if (!/^\d{4}-\d{2}-\d{2}$/.test(String(body.promised || ''))) return res.status(400).json({ error: 'Choose the date you will deliver' });
    result = await serverRpc('portal_po_confirm', { p_session: session, p_po: body.id, p_promised: body.promised, p_note: text(body.note, 1000) });
  } else if (body.action === 'bill') {
    // Suppliers: send their invoice for an approved order; it arrives as a draft bill for staff to check
    if (!UUID.test(String(body.id || ''))) return res.status(400).json({ error: 'Order not found' });
    if (!/^\d{4}-\d{2}-\d{2}$/.test(String(body.date || ''))) return res.status(400).json({ error: 'Enter the invoice date' });
    result = await serverRpc('portal_submit_bill', { p_session: session, p_po: body.id, p_vendor_ref: text(body.ref, 60), p_bill_date: body.date, p_note: text(body.note, 1000) });
  } else {
    return res.status(400).json({ error: 'Unknown action' });
  }
  if (!result.ok) return res.status(result.status).json({ error: result.error });
  return res.status(200).json(result.data ?? { ok: true });
}
