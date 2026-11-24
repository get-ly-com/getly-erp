import { FormEvent, useState } from 'react';
import { fmtDate, fmtMoney, publicRpc, PublicShell, usePublicData } from '@/components/PublicPage';

// A member's own banking page: accounts, balances, recent transactions, loans, and requests to the co-op.
export default function MemberPage() {
  const { token, data, error, reload } = usePublicData<any>('fin_member_portal');
  const [kind, setKind] = useState('statement');
  const [message, setMessage] = useState('');
  const [note, setNote] = useState('');

  const send = async (e: FormEvent) => {
    e.preventDefault();
    try { await publicRpc('fin_member_request', { p_token: token, p_kind: kind, p_message: message }); setMessage(''); setNote('Sent. We will get back to you.'); await reload(); }
    catch (err: any) { setNote(err.message); }
  };

  return (
    <PublicShell title={data ? `${data.institution}: your accounts` : 'Your accounts'} error={error} loading={!data}>
      {data && (
        <div className="stack">
          <header><p className="muted small">{data.institution}</p><h1>Hello, {data.member}</h1></header>
          {data.accounts.map((a: any) => (
            <div key={a.number} className="card">
              <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}>
                <strong>{a.product} · {a.number}</strong><strong>{fmtMoney(a.balance, data.currency)}</strong>
              </div>
              <p className="muted small">{a.rate}% a year{a.maturity_date ? ` · matures ${fmtDate(a.maturity_date)}` : ''}{a.status === 'closed' ? ' · closed' : ''}</p>
              {a.txns.length > 0 && (
                <div className="table-wrap"><table><thead><tr><th>Date</th><th>What</th><th className="num">Amount</th></tr></thead>
                  <tbody>{a.txns.map((t: any, i: number) => <tr key={i}><td>{fmtDate(t.date)}</td><td>{t.kind}{t.reference ? ` · ${t.reference}` : ''}</td>
                    <td className="num">{t.kind === 'withdrawal' ? '−' : ''}{fmtMoney(t.amount, data.currency)}</td></tr>)}</tbody></table></div>
              )}
            </div>
          ))}
          {data.loans.map((l: any) => (
            <div key={l.number} className="card">
              <strong>Loan {l.number}</strong>
              <p className="small">Left to repay {fmtMoney(l.left, data.currency)}{l.next_due ? ` · next payment ${fmtMoney(l.next_amount, data.currency)} on ${fmtDate(l.next_due)}` : ''}</p>
            </div>
          ))}
          <form className="card" onSubmit={send}>
            <h2>Ask us</h2>
            <label>I need<select value={kind} onChange={(e) => setKind(e.target.value)}>
              <option value="statement">A statement</option><option value="withdrawal">To take money out</option><option value="details">To change my details</option><option value="other">Something else</option></select></label>
            <label>Message<textarea required rows={3} value={message} onChange={(e) => setMessage(e.target.value)} /></label>
            <button className="primary">Send</button>
            {note && <p className="small">{note}</p>}
          </form>
          {data.requests.length > 0 && <div className="card"><h2>Your requests</h2>{data.requests.map((r: any, i: number) => <p key={i} className="small">{fmtDate(r.created_at)} · {r.message} · {r.status === 'done' ? 'Done' : 'Open'}</p>)}</div>}
          <p className="muted small">Keep this link private. Anyone with it can see your balances.</p>
        </div>
      )}
    </PublicShell>
  );
}
