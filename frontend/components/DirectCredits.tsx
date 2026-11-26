import { useState } from 'react';
import { toast } from '@/components/Toast';
import { api, formatDate, money } from '@/lib/api';
import { currentTenantId } from '@/lib/db';

// Credit notes for the direct e-invoicing screens (Spain, Greece, Colombia; migration 1119). Lists the company's credit
// notes against invoices the tax authority accepted, shows where each one stands, and sends one on request. With
// automatic sending on, the queue sends them by itself.

type Credit = { id: string; invoice_id: string; number: string; amount: number; date: string; reason: string | null; invoice_number: string; currency: string | null };
type Sub = { invoice_id: string; status: string; kind?: string; credit_note_id?: string | null; errors?: { code: string; message?: string }[] };

const STATUS: Record<string, string> = { valid: 'Accepted', demo: 'Demo', queued: 'Waiting to send', submitting: 'Sending', submitted: 'Sent, waiting for answer', rejected: 'Rejected', failed: 'Not sent yet (will retry)', cancelled: 'Cancelled' };

export default function DirectCredits({ scheme, credits, submissions, canManage, onDone }: {
  scheme: 'verifactu' | 'mydata' | 'dian'; credits: Credit[]; submissions: Sub[]; canManage: boolean; onDone: () => void;
}) {
  const [busy, setBusy] = useState('');
  const accepted = new Set(submissions.filter((s) => s.kind !== 'credit' && s.status === 'valid').map((s) => s.invoice_id));
  const byCredit = new Map(submissions.filter((s) => s.kind === 'credit' && s.credit_note_id).map((s) => [s.credit_note_id!, s]));
  const rows = credits.filter((c) => accepted.has(c.invoice_id) || byCredit.has(c.id));

  const send = async (c: Credit) => {
    setBusy(c.id);
    try {
      const r: any = await api.post(`/api/einvoice/${scheme}`, { tenant: await currentTenantId(), action: 'send_credit', invoice_id: c.invoice_id, credit_note_id: c.id });
      if (['accepted', 'valid', 'demo', 'submitted'].includes(r.status)) toast.info(r.status === 'demo' ? 'Demo: built, not sent' : r.status === 'submitted' ? 'Sent; waiting for the answer' : 'Credit note accepted');
      else toast.error('Not accepted', { detail: (r.errors || []).map((e: any) => (typeof e === 'string' ? e : `${e.code}: ${e.message}`)).slice(0, 3).join(' · ') });
    } catch (err: any) { toast.error('Not sent', { detail: err.message }); }
    setBusy('');
    onDone();
  };

  return (
    <section className="card stack">
      <h3>Credit notes</h3>
      <p className="muted small">Credit notes against invoices the tax authority accepted. Each one is sent as a correction that refers to the original invoice.</p>
      {rows.length === 0 ? <p className="muted">No credit notes against accepted invoices.</p> : (
        <table className="table">
          <thead><tr><th>Credit note</th><th>For invoice</th><th style={{ textAlign: 'right' }}>Amount</th><th>Status</th><th /></tr></thead>
          <tbody>
            {rows.map((c) => {
              const sub = byCredit.get(c.id);
              const done = sub && ['valid', 'demo', 'submitted', 'submitting', 'cancelled'].includes(sub.status);
              return (
                <tr key={c.id}>
                  <td>{c.number}<div className="muted small">{formatDate(c.date)}{c.reason ? ` · ${c.reason}` : ''}</div></td>
                  <td>{c.invoice_number}</td>
                  <td style={{ textAlign: 'right' }}>{money(c.amount, c.currency || 'EUR')}</td>
                  <td>{sub ? (STATUS[sub.status] || sub.status) : 'Not sent'}{sub?.errors?.length ? <div className="error small">{sub.errors.slice(0, 2).map((e) => e.message || e.code).join(' · ')}</div> : null}</td>
                  <td>{canManage && !done && <button className="small" disabled={busy === c.id} onClick={() => send(c)}>{busy === c.id ? 'Sending…' : 'Send'}</button>}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      )}
    </section>
  );
}
