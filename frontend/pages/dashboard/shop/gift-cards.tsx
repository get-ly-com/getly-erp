import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

export default function ShopGiftCards() {
  return <AppShell><GiftCardsApp /></AppShell>;
}

// Shows codes in groups of four so they are easy to read out
const showCode = (code: string) => (code || '').replace(/(.{4})(?=.)/g, '$1-');

const STATUS: Record<string, [string, string]> = {
  active: ['paid', 'Active'],
  used: ['void', 'Used up'],
  expired: ['overdue', 'Expired'],
  void: ['cancelled', 'Cancelled']
};
const PAID_BY: Record<string, string> = { cash: 'Cash', card: 'Card', bank: 'Bank transfer' };

function GiftCardsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [issuing, setIssuing] = useState(false);
  const [viewing, setViewing] = useState<any>(null);
  const [check, setCheck] = useState('');
  const [checked, setChecked] = useState<any>(null);
  const [checkProblem, setCheckProblem] = useState('');

  const load = useCallback(async (term?: string) => {
    try {
      setData(await rpc('commerce', 'list_gift_cards', { p_search: term || null }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    const timer = setTimeout(() => { if (data) load(search); }, 300);
    return () => clearTimeout(timer);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [search]);

  const lookUp = async (event: FormEvent) => {
    event.preventDefault();
    setCheckProblem(''); setChecked(null);
    try {
      setChecked(await rpc('commerce', 'gift_card_balance', { p_code: check }));
    } catch (err: any) {
      setCheckProblem(err.message);
    }
  };

  const cur = data?.currency || 'USD';
  const head = (
    <div className="page-head">
      <div>
        <h1>Gift cards</h1>
        <p className="muted">Sell gift cards and take them at the register. Money for an unused card is owed to the customer, so it sits in Gift Cards Outstanding until the card is spent.</p>
      </div>
      {canEdit && data && <button type="button" className="primary" onClick={() => setIssuing(true)}>Sell a gift card</button>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Gift cards didn’t load" message={error} onRetry={() => load(search)} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={5} columns={6} /></div>;

  const soon = data.cards.filter((c: any) => c.status === 'active' && c.expires_on && Number(c.current_balance) > 0
    && new Date(c.expires_on).getTime() - Date.now() < 30 * 864e5 && new Date(c.expires_on).getTime() > Date.now());
  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="No card with money left expires in the next 30 days." items={[
        soon.length > 0 && { label: `${soon.length} ${soon.length === 1 ? 'card expires' : 'cards expire'} within 30 days with ${amount(soon.reduce((n: number, c: any) => n + Number(c.current_balance), 0), cur)} unspent`, tone: 'warn' }
      ]} />

      <div className="stats">
        <div className="card"><div className="stat-label">Still to be spent</div><div className="stat-value">{amount(data.outstanding, cur)}</div><span className="muted">Owed to card holders</span></div>
        <div className="card"><div className="stat-label">Sold in all</div><div className="stat-value">{amount(data.sold, cur)}</div><span className="muted">Value put on cards</span></div>
        <div className="card"><div className="stat-label">Cards in use</div><div className="stat-value">{data.active}</div><span className="muted">Active and not expired</span></div>
      </div>

      <form className="card" onSubmit={lookUp} style={{ maxWidth: 560 }}>
        <h3 className={s.title}>Check a balance</h3>
        <div className="form-grid">
          <label>Gift card code<input value={check} onChange={(e) => setCheck(e.target.value)} placeholder="Type or scan the code" required autoComplete="off" /></label>
        </div>
        <ErrorNotice message={checkProblem} />
        {checked && (
          <p style={{ margin: '8px 0 0' }}>
            <strong>{amount(checked.current_balance, checked.currency)}</strong> left of {amount(checked.initial_balance, checked.currency)}{' '}
            <span className={`badge ${(STATUS[checked.status] || ['', ''])[0]}`}>{(STATUS[checked.status] || ['', checked.status])[1]}</span>
            {checked.expires_on && <span className="muted small"> · expires {new Date(checked.expires_on).toLocaleDateString()}</span>}
          </p>
        )}
        <div className="form-actions"><button type="submit">Check</button>{checked && <button type="button" onClick={() => setViewing(checked)}>See history</button>}</div>
      </form>

      <section className="card">
        <div className={s.title} style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap', alignItems: 'center' }}>
          <h3 style={{ margin: 0 }}>All gift cards</h3>
          <input type="search" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Search code or customer" aria-label="Search gift cards" style={{ maxWidth: 260 }} />
        </div>
        {data.cards.length === 0
          ? <EmptyState compact title={search ? 'No gift cards match' : 'No gift cards yet'} line={search ? 'Try another code or name.' : 'Sell your first gift card and it shows up here.'}
              action={canEdit && !search ? { label: 'Sell a gift card', onClick: () => setIssuing(true) } : undefined} />
          : (
            <div className={`table-wrap ${s.hide2} ${s.hide3} ${s.hide6}`}>
              <table>
                <thead><tr><th>Code</th><th>Customer</th><th>Sold</th><th className="num">Value</th><th className="num">Left</th><th>Expires</th><th>Status</th></tr></thead>
                <tbody>
                  {data.cards.map((card: any) => {
                    const [tone, label] = STATUS[card.status] || ['', card.status];
                    return (
                      <tr key={card.id} onClick={() => setViewing(card)} style={{ cursor: 'pointer' }}>
                        <td><button type="button" className="link" onClick={() => setViewing(card)}>{showCode(card.code)}</button></td>
                        <td>{card.customer_name || <span className="muted">Anyone</span>}</td>
                        <td>{new Date(card.created_at).toLocaleDateString()}<div className="muted small">{PAID_BY[card.paid_by] || card.paid_by}</div></td>
                        <td className="num">{amount(card.initial_balance, card.currency)}</td>
                        <td className="num">{amount(card.current_balance, card.currency)}</td>
                        <td>{card.expires_on ? new Date(card.expires_on).toLocaleDateString() : <span className="muted">Never</span>}</td>
                        <td><span className={`badge ${tone}`}>{label}</span></td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
      </section>

      {issuing && <IssueCard currency={cur} sameCurrency={data.currency === data.base_currency} onClose={() => setIssuing(false)} onDone={(card) => { setIssuing(false); setViewing(card); load(search); }} />}
      {viewing && <CardHistory card={viewing} onClose={() => setViewing(null)} />}
    </div>
  );
}

function IssueCard({ currency, sameCurrency, onClose, onDone }: { currency: string; sameCurrency: boolean; onClose: () => void; onDone: (card: any) => void }) {
  const [form, setForm] = useState({ amount: '', paid_by: 'card', code: '', expires_on: '', note: '' });
  const [customer, setCustomer] = useState<any>(null);
  const [query, setQuery] = useState('');
  const [found, setFound] = useState<any[]>([]);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((f) => ({ ...f, [key]: value }));

  useEffect(() => {
    if (!query.trim()) { setFound([]); return; }
    const timer = setTimeout(() => {
      rpc('commerce', 'find_customers', { p_search: query }).then((rows) => setFound(rows || [])).catch(() => setFound([]));
    }, 250);
    return () => clearTimeout(timer);
  }, [query]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        const card = await rpc('commerce', 'issue_gift_card', {
          p_data: { amount: Number(form.amount), paid_by: form.paid_by, code: form.code || null, expires_on: form.expires_on || null, note: form.note || null, customer_id: customer?.id || null }
        });
        toast.success('Gift card sold', { detail: `${showCode(card.code)} holds ${amount(card.initial_balance, card.currency)}` });
        onDone(card);
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };

  return (
    <Modal title="Sell a gift card" onClose={onClose}>
      <form onSubmit={submit}>
        {!sameCurrency && <p className="notice">Gift cards work when the shop sells in your company currency. Change it in Shop settings first.</p>}
        <div className="form-grid">
          <label>Amount ({currency})<input type="number" min="0.01" max="100000" step="0.01" required value={form.amount} onChange={(e) => set('amount', e.target.value)} autoFocus /></label>
          <label>Paid by
            <select value={form.paid_by} onChange={(e) => set('paid_by', e.target.value)}>
              <option value="card">Card</option>
              <option value="cash">Cash</option>
              <option value="bank">Bank transfer</option>
            </select>
          </label>
          <label>Code<input value={form.code} onChange={(e) => set('code', e.target.value)} placeholder="Leave blank to make one" maxLength={30} autoComplete="off" /></label>
          <label>Expires<input type="date" value={form.expires_on} onChange={(e) => set('expires_on', e.target.value)} /></label>
          <label>Customer
            {customer
              ? <span>{customer.name} <button type="button" className="small" onClick={() => setCustomer(null)}>Change</button></span>
              : <input value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Optional, search by name" />}
          </label>
          <label>Note<input value={form.note} onChange={(e) => set('note', e.target.value)} maxLength={300} placeholder="Optional" /></label>
        </div>
        {!customer && found.length > 0 && (
          <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: '8px 0', gap: 4 }}>
            {found.slice(0, 6).map((c) => <li key={c.id}><button type="button" className="small" onClick={() => { setCustomer(c); setQuery(''); }}>{c.name}{c.email ? ` · ${c.email}` : ''}</button></li>)}
          </ul>
        )}
        {form.paid_by === 'cash' && <p className="muted small">Cash for a gift card is not part of the register’s cash sales, so the drawer count will show it as over. Card or bank keeps the drawer tidy.</p>}
        <ErrorNotice message={problem} />
        <div className="form-actions">
          <button className="primary" disabled={busy || !sameCurrency}>Sell gift card</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function CardHistory({ card, onClose }: { card: any; onClose: () => void }) {
  const [rows, setRows] = useState<any[] | null>(null);
  const [problem, setProblem] = useState('');
  useEffect(() => {
    rpc('commerce', 'gift_card_history', { p_card: card.id }).then(setRows).catch((err: any) => setProblem(err.message));
  }, [card.id]);
  const [tone, label] = STATUS[card.status] || ['', card.status];
  return (
    <Modal title={`Gift card ${showCode(card.code)}`} onClose={onClose}>
      <p style={{ marginTop: 0 }}>
        <strong>{amount(card.current_balance, card.currency)}</strong> left of {amount(card.initial_balance, card.currency)} <span className={`badge ${tone}`}>{label}</span>
      </p>
      <p className="muted small">
        {card.customer_name ? `For ${card.customer_name}. ` : ''}
        {card.expires_on ? `Expires ${new Date(card.expires_on).toLocaleDateString()}.` : 'Never expires.'}
        {card.note ? ` ${card.note}` : ''}
      </p>
      <ErrorNotice message={problem} />
      {!rows && !problem && <SkeletonTable rows={3} columns={3} />}
      {rows && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>When</th><th>What</th><th className="num">Amount</th><th className="num">Left after</th></tr></thead>
            <tbody>
              {rows.map((row) => (
                <tr key={row.id}>
                  <td>{new Date(row.created_at).toLocaleString()}</td>
                  <td>{row.kind === 'issue' ? 'Sold' : `Used on sale #${row.order_number ?? ''}`}</td>
                  <td className="num">{Number(row.amount) > 0 ? '+' : '−'}{amount(Math.abs(Number(row.amount)), card.currency)}</td>
                  <td className="num">{amount(row.balance_after, card.currency)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
    </Modal>
  );
}
