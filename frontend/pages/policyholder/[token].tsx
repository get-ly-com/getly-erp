import { FormEvent, useState } from 'react';
import { fmtDate, fmtMoney, publicRpc, PublicShell, usePublicData } from '@/components/PublicPage';

// A policyholder's own page: policies, instalments (with pay-now links), claims, and reporting a new claim.
export default function PolicyholderPage() {
  const { token, data, error, reload } = usePublicData<any>('ins_policyholder_portal');
  const [claim, setClaim] = useState<any | null>(null);
  const [note, setNote] = useState('');

  const report = async (e: FormEvent) => {
    e.preventDefault();
    try { const n = await publicRpc<number>('ins_portal_claim', { p_token: token, p_data: claim }); setClaim(null); setNote(`Claim ${n} reported. We will be in touch.`); await reload(); }
    catch (err: any) { setNote(err.message); }
  };

  return (
    <PublicShell title={data ? `${data.company}: your policies` : 'Your policies'} error={error} loading={!data}>
      {data && (
        <div className="stack">
          <header><p className="muted small">{data.company}</p><h1>Hello, {data.insured}</h1></header>
          {note && <div className="card"><p>{note}</p></div>}
          {data.policies.map((p: any) => (
            <div key={p.id} className="card">
              <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}><strong>{p.product} · policy {p.number}</strong><span>{p.status === 'active' ? 'In force' : 'Cancelled'}</span></div>
              <p className="small">Cover {fmtDate(p.start_date)} to {fmtDate(p.end_date)} · insured for {fmtMoney(p.sum_insured, data.currency)} · premium {fmtMoney(p.premium, data.currency)}</p>
              <div className="table-wrap"><table><thead><tr><th>Due</th><th className="num">Amount</th><th>Status</th></tr></thead>
                <tbody>{p.instalments.filter((i: any) => !i.cancelled).map((i: any) => (
                  <tr key={i.n}><td>{fmtDate(i.due_date)}</td><td className="num">{fmtMoney(i.amount, data.currency)}</td>
                    <td>{i.paid ? 'Paid' : i.pay_token ? <a className="button primary small" href={`/pay/${i.pay_token}`}>Pay now</a> : i.invoice ? 'Invoice sent' : 'Not due yet'}</td></tr>
                ))}</tbody></table></div>
              {p.status === 'active' && <button onClick={() => { setNote(''); setClaim({ policy_id: p.id, loss_date: '', description: '' }); }}>Report a claim</button>}
            </div>
          ))}
          {claim && (
            <form className="card" onSubmit={report}>
              <h2>Report a claim</h2>
              <label>When did it happen?<input required type="date" max={new Date().toISOString().slice(0, 10)} value={claim.loss_date} onChange={(e) => setClaim({ ...claim, loss_date: e.target.value })} /></label>
              <label>What happened?<textarea required rows={4} minLength={10} value={claim.description} onChange={(e) => setClaim({ ...claim, description: e.target.value })} /></label>
              <label>Rough cost (if you know)<input type="number" min="0" step="0.01" value={claim.claimed_amount || ''} onChange={(e) => setClaim({ ...claim, claimed_amount: e.target.value })} /></label>
              <div className="row" style={{ gap: 8 }}><button type="button" onClick={() => setClaim(null)}>Cancel</button><button className="primary">Send</button></div>
            </form>
          )}
          {data.claims.length > 0 && (
            <div className="card"><h2>Your claims</h2>
              {data.claims.map((k: any) => <p key={k.number} className="small">Claim {k.number} · policy {k.policy} · {fmtDate(k.loss_date)} · {k.status === 'paid' ? `paid ${fmtMoney(k.paid_amount, data.currency)} on ${fmtDate(k.paid_on)}` : k.status}</p>)}</div>
          )}
          <p className="muted small">Keep this link private.</p>
        </div>
      )}
    </PublicShell>
  );
}
