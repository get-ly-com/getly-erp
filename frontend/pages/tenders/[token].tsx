import { FormEvent, useEffect, useState } from 'react';
import { fmtMoney, publicRpc, PublicShell, usePublicData } from '@/components/PublicPage';

// Public tender page: open tenders, either sealed bid submission with a receipt code and
// withdrawal, or (for a live auction) repeated bidding with a live rank/leaderboard view.
export default function TenderPortal() {
  const { token, data, error, reload } = usePublicData<any>('ps_public_tenders');
  const [bid, setBid] = useState<any | null>(null);
  const [receipt, setReceipt] = useState<any | null>(null);
  const [withdraw, setWithdraw] = useState('');
  const [note, setNote] = useState('');
  const [status, setStatus] = useState<Record<string, any>>({});
  const [receipts, setReceipts] = useState<Record<string, string>>({});
  const when = (v: string) => new Date(v).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });

  // Poll every receipt we hold (one per auction we've bid in) so the bidder sees their live rank
  // and the leading price without needing to resubmit.
  useEffect(() => {
    if (!data) return;
    const auctions = data.tenders.filter((t: any) => t.is_auction && t.status === 'open' && receipts[t.id]);
    if (auctions.length === 0) return;
    const poll = () => auctions.forEach((t: any) => publicRpc('ps_auction_status', { p_token: token, p_tender: t.id, p_receipt: receipts[t.id] })
      .then((s) => setStatus((prev) => ({ ...prev, [t.id]: s }))).catch(() => {}));
    poll();
    const id = setInterval(poll, 5000);
    return () => clearInterval(id);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [data, token, receipts]);

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    try {
      const r = await publicRpc('ps_tender_bid', { p_token: token, p_tender: bid.tender_id, p_data: bid });
      setReceipts((prev) => ({ ...prev, [bid.tender_id]: r.receipt }));
      if (data.tenders.find((t: any) => t.id === bid.tender_id)?.is_auction) {
        setNote(''); setBid((b: any) => ({ ...b, amount: '' })); // stay open for the next lower bid
      } else { setReceipt(r); setBid(null); setNote(''); }
      await reload();
    } catch (err: any) { setNote(err.message); }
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
            <p className="muted small">Sealed tenders: nobody at {data.organisation} can see your bid until the published opening time. A live auction is different — you'll see your rank and the leading price, and can resubmit a lower price any time before it closes.</p></header>
          {receipt && <div className="card"><h2>Bid received for {receipt.tender}</h2><p>Your receipt code is <strong>{receipt.receipt}</strong>. Keep it: you need it to withdraw the bid before {when(receipt.closes_at)}.</p></div>}
          {note && <p className="small">{note}</p>}
          {data.tenders.map((t: any) => {
            const live = status[t.id];
            return (
            <div key={t.id} className="card">
              <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}><strong>{t.number} · {t.title}</strong>
                <span>{t.is_auction && t.status === 'open' ? `Live auction · closes ${when(t.closes_at)}` : t.status === 'open' ? `Closes ${when(t.closes_at)}` : t.status === 'awarded' ? `Awarded to ${t.winner} (${fmtMoney(t.winning_amount, data.currency)})` : t.status === 'closed' ? 'Closed' : 'Bids opened'}</span></div>
              <p className="small" style={{ whiteSpace: 'pre-wrap' }}>{t.description}</p>
              {t.is_auction && t.status === 'open' && live && !live.error && (
                <div className="card" style={{ background: 'var(--surface-2, #f7f7f8)' }}>
                  <p className="small">Your price: <strong>{fmtMoney(live.your_amount, data.currency)}</strong> · rank <strong>{live.your_rank}</strong> of {live.bid_count}
                    {live.is_leading ? ' — you are leading' : ` — leading price is ${fmtMoney(live.leading_amount, data.currency)}`}</p>
                </div>
              )}
              {t.status === 'open' && (bid?.tender_id === t.id ? (
                <form onSubmit={submit} className="stack">
                  <div className="form-grid">
                    <label>Company<input required value={bid.bidder || ''} onChange={(e) => setBid({ ...bid, bidder: e.target.value })} /></label>
                    <label>Email<input required type="email" value={bid.email || ''} onChange={(e) => setBid({ ...bid, email: e.target.value })} /></label>
                    <label>Phone<input value={bid.phone || ''} onChange={(e) => setBid({ ...bid, phone: e.target.value })} /></label>
                    <label>Tax number<input value={bid.tax_number || ''} onChange={(e) => setBid({ ...bid, tax_number: e.target.value })} /></label>
                    <label>Your total price ({data.currency})<input required type="number" min="0.01" step="0.01" value={bid.amount || ''} onChange={(e) => setBid({ ...bid, amount: e.target.value })} /></label>
                  </div>
                  {!t.is_auction && <label>Your offer (method, timing, conditions)<textarea rows={4} value={bid.notes || ''} onChange={(e) => setBid({ ...bid, notes: e.target.value })} /></label>}
                  <div className="row" style={{ gap: 8 }}><button type="button" onClick={() => setBid(null)}>Cancel</button><button className="primary">{t.is_auction ? (receipts[t.id] ? 'Submit a lower price' : 'Submit your first bid') : 'Submit sealed bid'}</button></div>
                </form>
              ) : <button onClick={() => { setReceipt(null); setBid({ tender_id: t.id, bidder: bid?.bidder, email: bid?.email }); }}>{t.is_auction && receipts[t.id] ? 'Bid again, lower' : 'Submit a bid'}</button>)}
            </div>
            );
          })}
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
