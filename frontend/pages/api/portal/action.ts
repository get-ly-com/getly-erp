import type { NextApiRequest, NextApiResponse } from 'next';
import { noStore, portalSession, sameOrigin, serverRpc } from '@/lib/serverRpc';
import { deviceOf } from '@/lib/portalLook';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Changes a portal user can make: raise a support request, ask a question, send feedback, vote on a help article, send a secure message, answer a quote (customers),
// confirm an order, send a delivery notice or update their details (suppliers)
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
  } else if (body.action === 'question') {
    result = await serverRpc('portal_question_ask', { p_session: session, p_question: text(body.question, 2001) });
  } else if (body.action === 'feedback') {
    if (!Number.isInteger(body.rating) || body.rating < 1 || body.rating > 5) return res.status(400).json({ error: 'Choose from 1 to 5 stars' });
    result = await serverRpc('portal_feedback_send', { p_session: session, p_rating: body.rating, p_area: text(body.area, 60), p_comment: text(body.comment, 2001) });
  } else if (body.action === 'help_vote') {
    if (!UUID.test(String(body.id || '')) || typeof body.helpful !== 'boolean') return res.status(400).json({ error: 'This article is no longer here' });
    result = await serverRpc('portal_help_vote', { p_session: session, p_id: body.id, p_helpful: body.helpful });
  } else if (body.action === 'visit') {
    // Counted for the company's portal report, at most once an hour per person
    result = await serverRpc('portal_visit', { p_session: session, p_device: deviceOf(req.headers['user-agent']) });
  } else if (body.action === 'secure') {
    // A secure message the browser already encrypted; the database settles who gets it and applies the company's rules
    result = await serverRpc('portal_secure_send', {
      p_session: session,
      p_data: {
        ciphertext: text(body.ciphertext, 70001), iv: text(body.iv, 40), salt: text(body.salt, 40), proof: text(body.proof, 60), password_proof: text(body.password_proof, 60), link_key: text(body.link_key, 60),
        has_password: body.has_password === true, recipient: text(body.recipient, 40), reference: text(body.reference, 200), ticket: text(body.ticket, 9),
        ...(typeof body.days === 'string' ? { days: text(body.days, 5) } : {}),
        ...(typeof body.burn === 'boolean' ? { burn: body.burn } : {})
      }
    });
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
  } else if (body.action === 'delivery') {
    // Suppliers: tell the company what is on the way for an order (a delivery notice)
    if (!UUID.test(String(body.id || ''))) return res.status(400).json({ error: 'Order not found' });
    const day = (value: unknown) => (typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value) ? value : '');
    if (!day(body.ship_date) || !day(body.arrive_date)) return res.status(400).json({ error: 'Enter the dispatch and arrival dates' });
    const lines = Array.isArray(body.lines) ? body.lines.slice(0, 500).map((line: any) => ({
      po_line: Number.isInteger(line?.po_line) ? line.po_line : null,
      quantity: typeof line?.quantity === 'string' || typeof line?.quantity === 'number' ? String(line.quantity).slice(0, 20) : '',
      lot_number: text(line?.lot_number, 60),
      expiry_date: day(line?.expiry_date)
    })) : [];
    result = await serverRpc('portal_send_delivery', {
      p_session: session,
      p_po: body.id,
      p_data: { ship_date: body.ship_date, arrive_date: body.arrive_date, carrier: text(body.carrier, 80), tracking: text(body.tracking, 80), note: text(body.note, 1000), lines }
    });
  } else {
    return res.status(400).json({ error: 'Unknown action' });
  }
  if (!result.ok) return res.status(result.status).json({ error: result.error });
  return res.status(200).json(result.data ?? { ok: true });
}
