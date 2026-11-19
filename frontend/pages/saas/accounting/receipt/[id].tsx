import { plainError } from '../../../../lib/plainError';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// A receipt for one payment received against an invoice. "Print or save as PDF" uses the browser's own PDF printer.
// Part payments (deposits) get their own receipt showing what is still owed after them.

type Receipt = {
  company: string;
  number: string | null;
  payment: { id: string; date: string; amount: number; reference: string | null; voided: boolean; method: string | null };
  invoice: { id: string; number: string; date: string; total: number; currency: string; description: string | null; balance_after: number; balance_now: number };
  customer: { name: string | null; email: string | null; address: string | null; tax_number: string | null };
  fund: string | null;
  email_ready: boolean;
  emails: { to: string; status: string; error: string | null; at: string }[];
};

const EMAIL_STATUS: Record<string, string> = { queued: 'Waiting to send', sending: 'Sending', sent: 'Sent', failed: 'Failed' };

export default function ReceiptPage() {
  return <AppShell><ReceiptDocument /></AppShell>;
}

function ReceiptDocument() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const { canEdit } = useAccount();
  const [data, setData] = useState<Receipt | null>(null);
  const [error, setError] = useState('');
  const [to, setTo] = useState('');
  const { busy, run } = useSubmit();

  const load = () => rpc<Receipt>('accounting', 'payment_receipt', { p_payment: id })
    .then((r) => { setData(r); setTo((current) => current || r.customer.email || ''); setError(''); })
    .catch((err) => setError(err.message));
  useEffect(() => { if (id) load(); }, [id]);

  const email = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const res = await rpc<{ to: string }>('accounting', 'payment_receipt_email', { p_payment: id, p_to: to });
        toast.success('Receipt queued', { detail: `It goes to ${res.to} within 5 minutes.` });
        await load();
      } catch (err: any) {
        toast.error(err.message);
      }
    });
  };

  if (error) return <div className="stack"><ErrorNotice title="The receipt didn’t load" message={error} onRetry={() => { load(); }} /></div>;
  if (router.isReady && !id) return <div className="stack"><div className="card"><EmptyState icon="invoice" title="No receipt chosen" line="Open a receipt from a payment on an invoice." action={{ label: 'Go to invoices', href: '/saas/accounting' }} /></div></div>;
  if (!data) return <div className="stack"><div className="card"><SkeletonText lines={8} /></div></div>;

  const { payment: p, invoice: inv, customer: c } = data;
  const cur = inv.currency;

  return (
    <div className="stack">
      <div className="page-head no-print">
        <div>
          <p className="muted"><Link href={`/saas/accounting/invoice/${inv.id}`}>Invoice {inv.number}</Link></p>
          <h1>Receipt {data.number || ''}</h1>
        </div>
        <div className="row-actions">
          <button onClick={() => window.print()} disabled={p.voided}>Print or save as PDF</button>
        </div>
      </div>

      {p.voided && <p className="error no-print" role="alert">This payment was voided, so this receipt is no longer valid.</p>}

      <div className="card stack">
        <div className="row-actions" style={{ justifyContent: 'space-between', alignItems: 'flex-start' }}>
          <div>
            <h2 style={{ margin: 0 }}>{data.company}</h2>
            <div className="muted">{data.fund ? 'Donation receipt' : 'Payment receipt'}</div>
          </div>
          <div style={{ textAlign: 'right' }}>
            <strong>{data.number || 'No number'}</strong>
            <div className="muted">{formatDate(p.date)}</div>
          </div>
        </div>

        <div className="form-grid">
          <div>
            <div className="stat-label">Received from</div>
            {c.name || '—'}
            {c.address && <div className="muted wrap">{c.address}</div>}
            {c.tax_number && <div className="muted">Tax number {c.tax_number}</div>}
          </div>
          <div>
            <div className="stat-label">Amount received</div>
            <strong style={{ fontSize: '1.4em' }}>{money(p.amount, cur)}</strong>
          </div>
          <div>
            <div className="stat-label">Paid by</div>
            {p.method || '—'}{p.reference ? <div className="muted">Reference {p.reference}</div> : null}
          </div>
          <div>
            <div className="stat-label">{data.fund ? 'Donation to' : 'For invoice'}</div>
            {data.fund ? <>{data.fund}<div className="muted">Invoice {inv.number}</div></> : <>{inv.number}<div className="muted">dated {formatDate(inv.date)}</div></>}
          </div>
        </div>

        <div className="table-wrap">
          <table>
            <tbody>
              <tr><td>Invoice total</td><td className="num">{money(inv.total, cur)}</td></tr>
              <tr><td>This payment</td><td className="num">{money(p.amount, cur)}</td></tr>
              <tr><td><strong>Still owed after this payment</strong></td><td className="num"><strong>{money(inv.balance_after, cur)}</strong></td></tr>
            </tbody>
          </table>
        </div>

        {inv.balance_after <= 0
          ? <p>This invoice is paid in full.</p>
          : inv.balance_now < inv.balance_after && <p className="muted no-print">Later payments have since brought the balance to {money(inv.balance_now, cur)}.</p>}
        {data.fund
          ? <p>Thank you for your donation to {data.fund}. Your generosity makes our work possible.</p>
          : <p>Thank you for your payment.</p>}
      </div>

      {!p.voided && (
        <div className="card stack no-print">
          <h2>Email this receipt</h2>
          {!data.email_ready
            ? <p className="muted">Email is not connected for this company, so receipts cannot be sent from here yet. Print it or save it as a PDF instead.</p>
            : canEdit
              ? (
                <form className="row-actions" onSubmit={email}>
                  <label className="sr-only" htmlFor="receipt-to">Send to</label>
                  <input id="receipt-to" type="email" required aria-label="Send to" placeholder="customer@example.com" value={to} onChange={(e) => setTo(e.target.value)} style={{ maxWidth: 320 }} />
                  <button className="primary" disabled={busy}>Email receipt</button>
                </form>
              )
              : <p className="muted">Your role can only view this company.</p>}
          {data.emails.length > 0 && (
            <ul>
              {data.emails.map((m, n) => (
                <li key={n} className="muted">{EMAIL_STATUS[m.status] || m.status} to {m.to}, {formatDate(m.at)}{m.error ? `: ${plainError(m.error)}` : ''}</li>
              ))}
            </ul>
          )}
        </div>
      )}
    </div>
  );
}
