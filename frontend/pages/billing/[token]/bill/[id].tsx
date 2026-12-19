import { useEffect, useState } from 'react';
import { useRouter } from 'next/router';
import { fmtDate, fmtMoney, publicRpc, PublicShell } from '@/components/PublicPage';

// Public: one bill from a customer's subscription page (migration 6973), to read, print or save as PDF
export default function SubscriptionBill() {
  const { query, isReady } = useRouter();
  const token = typeof query.token === 'string' ? query.token : '';
  const id = typeof query.id === 'string' ? query.id : '';
  const [bill, setBill] = useState<any>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!isReady) return;
    if (!/^[0-9a-f]{64}$/.test(token) || !/^[0-9a-f-]{36}$/i.test(id)) { setError('Bill not found'); return; }
    publicRpc('sub_portal_invoice', { p_token: token, p_invoice: id }).then(setBill, (err: any) => setError(err.message || 'Bill not found'));
  }, [isReady, token, id]);

  const cur = bill?.currency;
  return (
    <PublicShell title={bill ? `${bill.company}: bill ${bill.number}` : 'Your bill'} error={error} loading={!bill && !error}>
      {bill && (
        <div className="stack">
          <div className="no-print" style={{ display: 'flex', gap: 12 }}>
            <a href={`/billing/${token}`}>Back to your subscription</a>
            <button type="button" className="primary" onClick={() => window.print()}>Print or save as PDF</button>
            {bill.pay_token && <a className="button" href={`/pay/${bill.pay_token}`}>Pay this bill</a>}
          </div>
          <div className="card">
            <header style={{ display: 'flex', justifyContent: 'space-between', gap: 16, flexWrap: 'wrap' }}>
              <div><h1 style={{ margin: 0 }}>{bill.company}</h1><p className="muted small">Bill {bill.number}</p></div>
              <div className="small" style={{ textAlign: 'right' }}>
                <div>Date {fmtDate(bill.date)}</div>
                {bill.due && <div>Due {fmtDate(bill.due)}</div>}
              </div>
            </header>
            <div className="small" style={{ margin: '16px 0' }}>
              <strong>For</strong>
              <div>{bill.customer?.name}</div>
              {bill.customer?.email && <div>{bill.customer.email}</div>}
              {bill.customer?.address && <div style={{ whiteSpace: 'pre-line' }}>{bill.customer.address}</div>}
              {bill.customer?.tax_number && <div>Tax number {bill.customer.tax_number}</div>}
            </div>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Description</th><th className="num">Quantity</th><th className="num">Price</th><th className="num">Amount</th></tr></thead>
                <tbody>
                  {bill.lines.map((l: any, i: number) => (
                    <tr key={i}>
                      <td>{l.description}</td>
                      <td className="num">{Number(l.quantity).toLocaleString()}</td>
                      <td className="num">{fmtMoney(l.unit_price, cur)}</td>
                      <td className="num">{fmtMoney(l.amount, cur)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <dl className="small" style={{ display: 'grid', gridTemplateColumns: 'auto auto', justifyContent: 'end', gap: '4px 16px', marginTop: 16 }}>
              {bill.subtotal != null && <><dt>Subtotal</dt><dd style={{ margin: 0, textAlign: 'right' }}>{fmtMoney(bill.subtotal, cur)}</dd></>}
              {Number(bill.tax) > 0 && <><dt>Tax</dt><dd style={{ margin: 0, textAlign: 'right' }}>{fmtMoney(bill.tax, cur)}</dd></>}
              <dt><strong>Total</strong></dt><dd style={{ margin: 0, textAlign: 'right' }}><strong>{fmtMoney(bill.amount, cur)}</strong></dd>
              {Number(bill.paid) > 0 && <><dt>Paid</dt><dd style={{ margin: 0, textAlign: 'right' }}>{fmtMoney(bill.paid, cur)}</dd></>}
              {Number(bill.credited) > 0 && <><dt>Credited</dt><dd style={{ margin: 0, textAlign: 'right' }}>{fmtMoney(bill.credited, cur)}</dd></>}
            </dl>
          </div>
        </div>
      )}
    </PublicShell>
  );
}
