import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import IssueCardModal from '@/components/IssueCardModal';
import RevealCard from '@/components/RevealCard';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SpendNav from '@/components/SpendNav';
import SubscriptionLeak from '@/components/SubscriptionLeak';
import UtilityCost from '@/components/UtilityCost';
import { toast } from '@/components/Toast';
import { money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { partnerPost } from '@/lib/partnerApi';
import { Card, useSpend } from '@/lib/spend';
import useSubmit from '@/lib/useSubmit';
import k from '@/styles/spend.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Spend() {
  return <AppShell><Cards /></AppShell>;
}

const BLANK = { id: '', employee_id: '', name: '', last4: '', network: 'visa', card_limit: '' };

function Cards() {
  const { data, error, setError, load } = useSpend();
  const account = useAccount();
  const [form, setForm] = useState<typeof BLANK | null>(null);
  const [paying, setPaying] = useState<Card | null>(null);
  const [pay, setPay] = useState({ amount: '', date: today(), from: '', note: '' });
  const { busy, run } = useSubmit();
  const [issuing, setIssuing] = useState(false);
  const [viewId, setViewId] = useState<string | null>(null);
  const [revealing, setRevealing] = useState<{ id: string; name: string; last4: string } | null>(null);
  const [issued, setIssued] = useState<Record<string, Issued>>({});
  const loadIssued = useCallback(() => {
    rpc<Issued[]>('spend', 'issued_cards').then((list) => setIssued(Object.fromEntries(list.map((c) => [c.id, c])))).catch(() => undefined);
  }, []);
  useEffect(() => { loadIssued(); }, [loadIssued]);

  // Freeze, unfreeze or cancel a Stripe-issued card
  const setIssuedStatus = (card: Card, status: 'active' | 'inactive' | 'canceled') => run(async () => {
    if (status === 'canceled' && !(await confirmDialog(`Cancel ${card.name} ••${card.last4} for good? It can’t be turned back on.`))) return;
    try {
      await partnerPost('/api/spend/issuing', { action: 'status', card: card.id, status });
      toast.success(status === 'active' ? 'Card unfrozen' : status === 'inactive' ? 'Card frozen' : 'Card cancelled');
      await load();
      loadIssued();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        await rpc('spend', 'save_card', {
          p_card: form.id || null, p_employee: form.employee_id || null, p_name: form.name, p_last4: form.last4,
          p_network: form.network, p_limit: form.card_limit ? Number(form.card_limit) : null, p_active: true
        });
        toast.success(form.id ? 'Card updated' : 'Card added');
        setForm(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const setActive = (card: Card, active: boolean) => run(async () => {
    try {
      await rpc('spend', 'save_card', {
        p_card: card.id, p_employee: card.employee_id, p_name: card.name, p_last4: card.last4,
        p_network: card.network, p_limit: card.card_limit, p_active: active
      });
      toast.success(active ? 'Card turned on' : 'Card turned off');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const payCard = (event: FormEvent) => {
    event.preventDefault();
    if (!paying) return;
    return run(async () => {
      try {
        await rpc('spend', 'pay_card', {
          p_card: paying.id, p_amount: Number(pay.amount), p_date: pay.date, p_from: pay.from, p_note: pay.note
        });
        toast.success('Card payment recorded', { detail: `${money(Number(pay.amount))} paid towards ${paying.name}` });
        setPaying(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!data) {
    return <div className="stack"><SpendNav />{error ? <ErrorNotice title="Could not load spend" message={error} onRetry={() => load()} /> : <><SkeletonStats count={3} /><SkeletonTable rows={3} columns={5} /></>}</div>;
  }

  const viewed = data.cards.find((c) => c.id === viewId) || null;

  return (
    <div className="stack">
      {revealing && <RevealCard card={revealing} onClose={() => setRevealing(null)} />}
      <SpendNav />
      <div className="page-head">
        <div>
          <h1>Company cards</h1>
          <p className="muted">Each card's spending posts to its card account when you review it. Paying the bill clears the balance.</p>
        </div>
        <div className="row-actions">
          <button onClick={() => setIssuing(true)} disabled={data.employees.length === 0}>Issue virtual card</button>
          <button className="primary" onClick={() => setForm({ ...BLANK, employee_id: data.employees[0]?.id || '' })}>Add card</button>
        </div>
      </div>

      <ErrorNotice message={error} />

      {data.cards.length > 0 && (
        <div className="stats">
          <div className="card"><span className="stat-label">Active cards</span><span className="stat-value">{data.cards.filter((c) => c.is_active).length}</span></div>
          <a className="card stat-link" href="/dashboard/spend/transactions"><span className="stat-label">Charges to review</span><span className="stat-value">{data.cards.reduce((sum, c) => sum + Number(c.to_review || 0), 0)}</span></a>
          <div className="card"><span className="stat-label">Balance owed</span><span className="stat-value">{money(data.cards.reduce((sum, c) => sum + (c.posted - c.paid), 0))}</span></div>
        </div>
      )}

      {(() => {
        const near = data.cards.filter((c) => c.is_active && c.card_limit && (c.posted - c.paid) >= 0.9 * Number(c.card_limit));
        const review = data.cards.reduce((sum, c) => sum + Number(c.to_review || 0), 0);
        return (near.length > 0 || review > 0) && (
          <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul>
              {review > 0 && <li><b>{review}</b> {review === 1 ? 'charge needs' : 'charges need'} a category. <a href="/dashboard/spend/transactions">Review charges</a></li>}
              {near.length > 0 && <li>{near.map((c) => c.name).join(', ')} {near.length === 1 ? 'is' : 'are'} at 90% or more of the card limit. Pay the balance to keep {near.length === 1 ? 'it' : 'them'} working.</li>}
            </ul>
          </div>
        );
      })()}

      {account?.isManager && account.tenantId && <SubscriptionLeak tenant={account.tenantId} />}

      {form && (
        <form className="card" onSubmit={save}>
          <h2>{form.id ? 'Edit card' : 'Add a card'}</h2>
          {data.employees.length === 0 ? (
            <p className="muted">Add the employee who holds the card in HR first.</p>
          ) : (
            <div className="form-grid">
              <label>Card holder
                <select required value={form.employee_id} onChange={(e) => setForm({ ...form, employee_id: e.target.value })}>
                  {data.employees.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}
                </select>
              </label>
              <label>Name<input required maxLength={60} placeholder="Sales team Visa" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
              <label>Last 4 digits<input required inputMode="numeric" pattern="[0-9]{4}" maxLength={4} value={form.last4} onChange={(e) => setForm({ ...form, last4: e.target.value.replace(/\D/g, '') })} /></label>
              <label>Network
                <select value={form.network} onChange={(e) => setForm({ ...form, network: e.target.value })}>
                  <option value="visa">Visa</option><option value="mastercard">Mastercard</option><option value="amex">Amex</option><option value="other">Other</option>
                </select>
              </label>
              <label>Limit (optional)<input type="number" min="1" step="any" value={form.card_limit} onChange={(e) => setForm({ ...form, card_limit: e.target.value })} /></label>
            </div>
          )}
          <div className="form-actions">
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy || data.employees.length === 0}>Save card</button>
          </div>
        </form>
      )}

      {issuing && <IssueCardModal employees={data.employees} onClose={() => setIssuing(false)} onIssued={() => { load(); loadIssued(); }} />}

      {paying && (
        <form className="card" onSubmit={payCard}>
          <h2>Pay {paying.name} ••{paying.last4}</h2>
          <p className="muted">Balance owed: {money(paying.posted - paying.paid)}</p>
          <div className="form-grid">
            <label>Amount<input required type="number" min="0.01" step="0.01" value={pay.amount} onChange={(e) => setPay({ ...pay, amount: e.target.value })} /></label>
            <label>Date<input required type="date" max={today()} value={pay.date} onChange={(e) => setPay({ ...pay, date: e.target.value })} /></label>
            <label>Paid from
              <select required value={pay.from} onChange={(e) => setPay({ ...pay, from: e.target.value })}>
                <option value="">Choose an account</option>
                {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
              </select>
            </label>
            <label>Note<input maxLength={300} value={pay.note} onChange={(e) => setPay({ ...pay, note: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setPaying(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Record payment</button>
          </div>
        </form>
      )}

      <p className="sr-only" aria-live="polite">{data.cards.length} cards</p>
      <div className="card table-wrap">
        {data.cards.length === 0 ? (
          <EmptyState compact icon="money" title="No company cards yet" line="Add a card, then import its statement on Transactions." />
        ) : (
          <table className={k.collapse}>
            <thead><tr><th>Card</th><th className={k.lo}>Holder</th><th className="num">To review</th><th className="num">Balance owed</th><th className={`num ${k.lo}`}>Limit</th><th /></tr></thead>
            <tbody>
              {data.cards.map((c) => (
                <tr key={c.id} className={c.is_active ? '' : 'muted'}>
                  <td><button type="button" className="link" onClick={() => setViewId(c.id)} aria-label={`Open ${c.name} details`}>{c.name}</button> <span className="muted">{c.network} ••{c.last4}</span>{!c.is_active && !issued[c.id] && <> <span className="badge inactive">Off</span></>}
                    {issued[c.id] && <IssuedLine card={issued[c.id]} />}</td>
                  <td className={k.lo}>{c.holder}</td>
                  <td className="num">{c.to_review}</td>
                  <td className="num">{money(c.posted - c.paid)}</td>
                  <td className={`num ${k.lo}`}>{c.card_limit ? money(c.card_limit) : '—'}</td>
                  <td className="num">
                    <button type="button" className="ghost small" onClick={() => { setPaying(c); setPay({ amount: String(Math.max(c.posted - c.paid, 0) || ''), date: today(), from: data.cash_accounts[0]?.id || '', note: '' }); }}>Pay</button>
                    {issued[c.id] && issued[c.id].provider_status !== 'canceled' && <>
                      <button type="button" className="ghost small" disabled={busy} onClick={() => setIssuedStatus(c, issued[c.id].provider_status === 'active' ? 'inactive' : 'active')}>{issued[c.id].provider_status === 'active' ? 'Freeze' : 'Unfreeze'}</button>
                      <button type="button" className="ghost small" onClick={() => setRevealing(c)} title="Show the full number, expiry and CVC in Stripe’s secure display">Reveal</button>
                      <button type="button" className="ghost small" disabled={busy} onClick={async () => { if ((await confirmDialog(`Cancel ${c.name} ••${c.last4} for good? It can't be turned back on.`))) setIssuedStatus(c, 'canceled'); }}>Cancel card</button>
                    </>}
                    {!issued[c.id] && <>
                    <button type="button" className="ghost small" onClick={() => setForm({ id: c.id, employee_id: c.employee_id, name: c.name, last4: c.last4, network: c.network, card_limit: c.card_limit ? String(c.card_limit) : '' })}>Edit</button>
                    <button type="button" className="ghost small" disabled={busy} onClick={() => setActive(c, !c.is_active)}>{c.is_active ? 'Turn off' : 'Turn on'}</button>
                    </>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {account?.isManager && account.tenantId && <UtilityCost tenant={account.tenantId} />}

      <Drawer open={!!viewed} title={viewed ? `${viewed.name} ••${viewed.last4}` : ''} subtitle={viewed ? `${viewed.holder} · ${viewed.network}` : undefined} onClose={() => setViewId(null)}
        footer={viewed && <>
          <a className="button" href="/dashboard/spend/transactions">See transactions</a>
          <button type="button" className="primary" onClick={() => { setPaying(viewed); setPay({ amount: String(Math.max(viewed.posted - viewed.paid, 0) || ''), date: today(), from: data.cash_accounts[0]?.id || '', note: '' }); setViewId(null); }}>Pay card</button>
        </>}>
        {viewed && (
          <dl className="stack">
            <div><dt className="stat-label">Balance owed</dt><dd className="stat-value">{money(viewed.posted - viewed.paid)}</dd></div>
            <div><dt className="stat-label">Status</dt><dd>{issued[viewed.id] ? <IssuedLine card={issued[viewed.id]} /> : <span className={`badge ${viewed.is_active ? 'active' : 'inactive'}`}>{viewed.is_active ? 'On' : 'Off'}</span>}</dd></div>
            <div><dt className="stat-label">Charges to review</dt><dd>{viewed.to_review}</dd></div>
            <div><dt className="stat-label">Posted to date</dt><dd>{money(viewed.posted)}</dd></div>
            <div><dt className="stat-label">Paid to date</dt><dd>{money(viewed.paid)}</dd></div>
            <div><dt className="stat-label">Limit</dt><dd>{viewed.card_limit ? money(viewed.card_limit) : 'No limit set'}</dd></div>
          </dl>
        )}
      </Drawer>
    </div>
  );
}

type Issued = { id: string; provider_status: 'active' | 'inactive' | 'canceled'; provider_mode: 'test' | 'live'; exp_month: number | null; exp_year: number | null;
  per_txn_limit: number | null; monthly_limit: number | null; policy: string | null; spent_this_month: number };

function IssuedLine({ card }: { card: Issued }) {
  const label = card.provider_status === 'active' ? 'Active' : card.provider_status === 'inactive' ? 'Frozen' : 'Cancelled';
  return (
    <div className="muted small">
      Virtual, Stripe{card.provider_mode === 'test' ? ' test' : ''} · <span className={`badge ${card.provider_status === 'active' ? 'approved' : card.provider_status === 'inactive' ? 'pending' : 'rejected'}`}>{label}</span>
      {card.exp_month && card.exp_year ? ` · expires ${String(card.exp_month).padStart(2, '0')}/${String(card.exp_year).slice(-2)}` : ''}
      {card.per_txn_limit ? ` · ${money(card.per_txn_limit)} a purchase` : ''}
      {card.monthly_limit ? ` · ${money(card.spent_this_month)} of ${money(card.monthly_limit)} this month` : ''}
      {card.policy ? ` · ${card.policy}` : ''}
    </div>
  );
}
