import Link from 'next/link';
import { useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { NameWithAvatar, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { copyText, publicLink, useAccountingData, useAction } from '@/components/IndustryKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Public tenders with sealed bids. Bids cannot be seen by anyone until the opening time.
export default function Tenders() {
  return <AppShell><TendersApp /></AppShell>;
}

const STATUS: Record<string, string> = { draft: 'Draft', open: 'Taking bids', opened: 'Bids opened', awarded: 'Awarded', cancelled: 'Cancelled' };
const local = (d: Date) => new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
const when = (v: string) => new Date(v).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });

// How a tender is judged: price alone (default) or price plus hand-scored criteria that must add
// up to 100 with it. Weights can only change before bids are opened, so scoring can't be gamed.
function ScoringEditor({ tender, act, busy, onDone }: { tender: any; act: any; busy: boolean; onDone: () => void }) {
  const [open, setOpen] = useState(false);
  const [priceWeight, setPriceWeight] = useState(tender.price_weight_pct);
  const [rows, setRows] = useState<{ label: string; weight_pct: number }[]>(tender.criteria.map((c: any) => ({ label: c.label, weight_pct: c.weight_pct })));
  if (!open) return <button className="small" onClick={() => setOpen(true)}>{tender.criteria.length > 0 ? 'Edit scoring criteria' : 'Score on more than price'}</button>;
  const total = Number(priceWeight || 0) + rows.reduce((s, r) => s + Number(r.weight_pct || 0), 0);
  const save = () => act(() => rpc('accounting', 'ps_tender_criteria_save', {
    p_tender: tender.id, p_price_weight: Number(priceWeight), p_criteria: rows.map((r) => ({ label: r.label, weight_pct: Number(r.weight_pct) })),
  }), 'Scoring criteria saved').then((r: any) => { if (r) { setOpen(false); onDone(); } });
  return (
    <div className="card" style={{ background: 'var(--surface-2, #f7f7f8)' }}>
      <p className="small">Weights must add up to 100. Price scores itself automatically (the cheapest bid gets full marks); everything else is scored by hand once bids are opened.</p>
      <label className="row" style={{ gap: 8 }}>Price weight %<input type="number" min={0} max={100} style={{ width: 80 }} value={priceWeight} onChange={(e) => setPriceWeight(Number(e.target.value))} /></label>
      {rows.map((r, i) => (
        <div key={i} className="row" style={{ gap: 8 }}>
          <input placeholder="e.g. Quality, Delivery time" value={r.label} onChange={(e) => setRows(rows.map((x, j) => j === i ? { ...x, label: e.target.value } : x))} />
          <input type="number" min={1} max={100} style={{ width: 80 }} value={r.weight_pct} onChange={(e) => setRows(rows.map((x, j) => j === i ? { ...x, weight_pct: Number(e.target.value) } : x))} />%
          <button type="button" className="small" onClick={() => setRows(rows.filter((_, j) => j !== i))}>Remove</button>
        </div>
      ))}
      {rows.length < 6 && <button type="button" className="small" onClick={() => setRows([...rows, { label: '', weight_pct: 0 }])}>Add criterion</button>}
      <p className="small muted">Total: {total}{total !== 100 && ' — must equal 100'}</p>
      <div className="form-actions"><button type="button" onClick={() => setOpen(false)}>Cancel</button><button className="primary" disabled={busy || total !== 100} onClick={save}>Save</button></div>
    </div>
  );
}

function TendersApp() {
  const { data, error, reload } = useAccountingData<any>('ps_tenders_list');
  const { busy, act } = useAction(reload);
  const [form, setForm] = useState<any | null>(null);

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Tenders didn’t load" message={error} onRetry={reload} /> : <SkeletonTable rows={5} columns={6} />}</div>;
  const save = () => act(() => rpc('accounting', 'ps_tender_save', { p_data: { ...form, closes_at: new Date(form.closes_at).toISOString(), opens_at: new Date(form.opens_at || form.closes_at).toISOString() } }), 'Tender saved').then((r) => r && setForm(null));

  const now = new Date();
  const toOpen = data.tenders.filter((t: any) => t.status === 'open' && new Date(t.opens_at) <= now);
  const toAward = data.tenders.filter((t: any) => t.status === 'opened');
  const closingSoon = data.tenders.filter((t: any) => t.status === 'open' && new Date(t.closes_at) > now && new Date(t.closes_at).getTime() - now.getTime() < 3 * 86400000);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Tenders" line="Publish what you want to buy, take sealed bids online, open them together after the deadline and award the contract.">
        {data.can_edit && <button className="primary" onClick={() => { const c = new Date(Date.now() + 14 * 86400000); c.setHours(12, 0, 0, 0); setForm({ closes_at: local(c), opens_at: local(new Date(c.getTime() + 3600000)) }); }}>New tender</button>}
        {data.tender_token && <button onClick={() => copyText(publicLink(`/tenders/${data.tender_token}`))}>Copy public tender page link</button>}
      </PageHead>
      {(toOpen.length > 0 || toAward.length > 0 || closingSoon.length > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {toOpen.length > 0 && <li>{toOpen.length} tender{toOpen.length === 1 ? ' is' : 's are'} past the opening time with bids still sealed: {toOpen.map((t: any) => t.number).join(', ')}</li>}
            {toAward.length > 0 && <li>{toAward.length} tender{toAward.length === 1 ? ' has' : 's have'} opened bids waiting for an award: {toAward.map((t: any) => t.number).join(', ')}</li>}
            {closingSoon.length > 0 && <li>{closingSoon.length} tender{closingSoon.length === 1 ? ' closes' : 's close'} within 3 days</li>}
          </ul>
        </div>
      )}
      <p className="muted small">Bids are sealed: until the opening time nobody here can see who bid or how much, only how many bids have come in.</p>

      {form && (
        <form className="card" onSubmit={(e) => { e.preventDefault(); save(); }}>
          <div className="form-grid">
            <label>Title<input required value={form.title || ''} onChange={(e) => setForm({ ...form, title: e.target.value })} /></label>
            <label>Charged to account<select required value={form.account_id || ''} onChange={(e) => setForm({ ...form, account_id: e.target.value })}><option value="">Choose…</option>{data.accounts.map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}</select></label>
            <label>Fund<select value={form.fund_id || ''} onChange={(e) => setForm({ ...form, fund_id: e.target.value })}><option value="">None</option>{data.funds.map((f: any) => <option key={f.id} value={f.id}>{f.name}</option>)}</select></label>
            <label>Our estimate (not shown publicly)<input type="number" min="0" value={form.estimate ?? ''} onChange={(e) => setForm({ ...form, estimate: e.target.value })} /></label>
            <label>Bids close<input required type="datetime-local" value={form.closes_at} onChange={(e) => setForm({ ...form, closes_at: e.target.value })} /></label>
            <label>Bids opened (at or after closing)<input required type="datetime-local" value={form.opens_at} onChange={(e) => setForm({ ...form, opens_at: e.target.value })} /></label>
          </div>
          <label>What you are buying (specification, conditions, how bids are judged)<textarea required rows={6} value={form.description || ''} onChange={(e) => setForm({ ...form, description: e.target.value })} /></label>
          <div className="form-actions"><button type="button" onClick={() => setForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save draft</button></div>
        </form>
      )}

      {data.tenders.map((t: any) => (
        <div key={t.id} className="card">
          <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap', gap: 8 }}>
            <strong>{t.number} · {t.title}</strong><span>{STATUS[t.status]}</span>
          </div>
          <p className="small muted">Closes {when(t.closes_at)} · opens {when(t.opens_at)}{t.fund ? ` · ${t.fund}` : ''}{t.estimate ? ` · estimate ${money(t.estimate)}` : ''}</p>
          <p className="small">{t.description}</p>
          <p className="small muted">Judged on: price {t.price_weight_pct}%{t.criteria.map((c: any) => `, ${c.label} ${c.weight_pct}%`).join('')}</p>
          {data.can_edit && ['draft', 'open'].includes(t.status) && <ScoringEditor tender={t} act={act} busy={busy} onDone={reload} />}
          {['open'].includes(t.status) && <p><strong>{t.bid_count}</strong> sealed bid{t.bid_count === 1 ? '' : 's'} received</p>}
          {t.bids && (
            <div className="table-wrap"><table className={k.collapse}><thead><tr><th>Bidder</th><th className="num">Price</th>{t.criteria.length > 0 && <th className="num">Score</th>}<th className={k.lo}>Submitted</th><th /></tr></thead>
              <tbody>{t.bids.map((b: any) => (
                <tr key={b.id}><td><NameWithAvatar name={b.bidder} /><div className="muted small">{b.email} {b.phone} {b.tax_number}</div>{b.notes && <div className="small">{b.notes}</div>}
                    {t.criteria.length > 0 && <div className="muted small">{t.criteria.map((c: any) => `${c.label}: ${b.scores?.[c.id] ?? '—'}`).join(' · ')}</div>}</td>
                  <td className="num">{money(b.amount)}</td>
                  {t.criteria.length > 0 && <td className="num">{b.weighted_score}</td>}
                  <td className={k.lo}>{when(b.submitted_at)}</td>
                  <td className="row" style={{ gap: 6 }}>
                    {!b.awarded && data.can_edit && t.status === 'opened' && t.criteria.length > 0 && <button className="small" onClick={() => {
                      const scores: { criterion_id: string; score: number }[] = [];
                      for (const c of t.criteria) {
                        const current = b.scores?.[c.id];
                        const v = window.prompt(`${c.label} — score 0 to 100` + (current != null ? ` (currently ${current})` : ''), current ?? '');
                        if (v === null) return;
                        const n = Number(v);
                        if (!Number.isFinite(n) || n < 0 || n > 100) { window.alert('Scores must be 0 to 100'); return; }
                        scores.push({ criterion_id: c.id, score: n });
                      }
                      act(() => rpc('accounting', 'ps_bid_score_save', { p_bid: b.id, p_scores: scores }), 'Scores saved');
                    }}>Score</button>}
                    {b.awarded ? <strong>Awarded</strong> : data.can_edit && t.status === 'opened' && <button className="small" onClick={() => {
                      const topScore = Math.max(...t.bids.map((x: any) => Number(x.weighted_score)));
                      const isTop = Number(b.weighted_score) >= topScore;
                      const note = !isTop ? window.prompt('This is not the top-scoring bid. Why does it win?') : (window.prompt('Award note (optional)') ?? undefined);
                      if (note === null || (!isTop && !note)) return;
                      act(() => rpc('accounting', 'ps_tender_award', { p_tender: t.id, p_bid: b.id, p_note: note || null }), 'Awarded, purchase order drafted');
                    }}>Award</button>}
                  </td></tr>
              ))}</tbody></table></div>
          )}
          {t.status === 'awarded' && t.po_id && <p className="small">Purchase order <Link href="/dashboard/accounting/purchase-orders">{t.po_number}</Link> drafted.{t.award_note && ` ${t.award_note}`}</p>}
          {data.can_edit && <div className="row" style={{ gap: 6, flexWrap: 'wrap' }}>
            {t.status === 'draft' && <button className="small" onClick={() => setForm({ ...t, closes_at: local(new Date(t.closes_at)), opens_at: local(new Date(t.opens_at)) })}>Edit</button>}
            {t.status === 'draft' && <button className="small" onClick={() => act(() => rpc('accounting', 'ps_tender_status', { p_id: t.id, p_action: 'publish', p_note: null }), 'Published on the tender page')}>Publish</button>}
            {t.status === 'open' && new Date(t.opens_at) <= new Date() && <button className="small" onClick={() => act(() => rpc('accounting', 'ps_tender_status', { p_id: t.id, p_action: 'open_bids', p_note: null }), 'Bids opened')}>Open the bids</button>}
            {!['awarded', 'cancelled'].includes(t.status) && <button className="small" onClick={() => { const n = window.prompt('Why cancel this tender?'); if (n) act(() => rpc('accounting', 'ps_tender_status', { p_id: t.id, p_action: 'cancel', p_note: n }), 'Tender cancelled'); }}>Cancel</button>}
          </div>}
          {t.opened_at && <p className="muted small">Opened {formatDate(t.opened_at)}</p>}
        </div>
      ))}
      {data.tenders.length === 0 && <div className="card"><EmptyState icon="invoice" title="No tenders yet" line="Create a tender, publish it, and bids come in sealed until the opening time." /></div>}
    </div>
  );
}
