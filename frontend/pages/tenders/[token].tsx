import { FormEvent, useState } from 'react';
import { fmtMoney, publicRpc, PublicShell, usePublicData } from '@/components/PublicPage';

// Public tender page: open tenders, sealed bid submission with a receipt code, withdrawal, and results.
export default function TenderPortal() {
  const { token, data, error, reload } = usePublicData<any>('ps_public_tenders');
  const [bid, setBid] = useState<any | null>(null);
  const [receipt, setReceipt] = useState<any | null>(null);
  const [withdraw, setWithdraw] = useState('');
  const [note, setNote] = useState('');
  const when = (v: string) => new Date(v).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    try { setReceipt(await publicRpc('ps_tender_bid', { p_token: token, p_tender: bid.tender_id, p_data: bid })); setBid(null); setNote(''); }
    catch (err: any) { setNote(err.message); }
  };
  const pull = async (e: FormEvent) => {
    e.preventDefault();
    try { await publicRpc('ps_tender_withdraw', { p_token: token, p_receipt: withdraw }); setWithdraw(''); setNote('Your bid was withdrawn.'); await reload(); }
    catch (err: any) { setNote(err.message); }
  };

  return (
    <PublicShell title={data ? `${data.organisation}: tenders` : 'Tenders'} error={error} loading={!data}>
      {data && (
        <div className="stack">
          <header><p className="muted small">{data.organisation}</p><h1>Tenders</h1>
            <p className="muted small">Bids are sealed. Nobody at {data.organisation} can see them until the published opening time.</p></header>
          {receipt && <div className="card"><h2>Bid received for {receipt.tender}</h2><p>Your receipt code is <strong>{receipt.receipt}</strong>. Keep it: you need it to withdraw the bid before {when(receipt.closes_at)}.</p></div>}
          {note && <p className="small">{note}</p>}
          {data.tenders.map((t: any) => (
            <div key={t.id} className="card">
              <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}><strong>{t.number} · {t.title}</strong>
                <span>{t.status === 'open' ? `Closes ${when(t.closes_at)}` : t.status === 'awarded' ? `Awarded to ${t.winner} (${fmtMoney(t.winning_amount, data.currency)})` : t.status === 'closed' ? 'Closed' : 'Bids opened'}</span></div>
              <p className="small" style={{ whiteSpace: 'pre-wrap' }}>{t.description}</p>
              {t.status === 'open' && (bid?.tender_id === t.id ? (
                <form onSubmit={submit} className="stack">
                  <div className="form-grid">
                    <label>Company<input required value={bid.bidder || ''} onChange={(e) => setBid({ ...bid, bidder: e.target.value })} /></label>
                    <label>Email<input required type="email" value={bid.email || ''} onChange={(e) => setBid({ ...bid, email: e.target.value })} /></label>
                    <label>Phone<input value={bid.phone || ''} onChange={(e) => setBid({ ...bid, phone: e.target.value })} /></label>
                    <label>Tax number<input value={bid.tax_number || ''} onChange={(e) => setBid({ ...bid, tax_number: e.target.value })} /></label>
                    <label>Your total price ({data.currency})<input required type="number" min="0.01" step="0.01" value={bid.amount || ''} onChange={(e) => setBid({ ...bid, amount: e.target.value })} /></label>
                  </div>
                  <label>Your offer (method, timing, conditions)<textarea rows={4} value={bid.notes || ''} onChange={(e) => setBid({ ...bid, notes: e.target.value })} /></label>
                  <div className="row" style={{ gap: 8 }}><button type="button" onClick={() => setBid(null)}>Cancel</button><button className="primary">Submit sealed bid</button></div>
                </form>
              ) : <button onClick={() => { setReceipt(null); setBid({ tender_id: t.id }); }}>Submit a bid</button>)}
            </div>
          ))}
          {data.tenders.length === 0 && <p className="muted">No tenders right now.</p>}
          <form className="card" onSubmit={pull}>
            <h2>Withdraw a bid</h2>
            <label>Receipt code<input required value={withdraw} onChange={(e) => setWithdraw(e.target.value)} /></label>
            <button>Withdraw</button>
          </form>
        </div>
      )}
    </PublicShell>
  );
}
