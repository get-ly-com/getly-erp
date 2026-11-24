import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ShopNav, { amount } from '@/components/ShopNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Store credit: money a customer can spend later, mostly from refunds. Each customer has one balance and one code.
// It is spent at the register (pick the customer, then "Use store credit") or on an open order from here.
export default function ShopStoreCredit() {
  return <AppShell><StoreCreditApp /></AppShell>;
}

const showCode = (code: string) => (code || '').replace(/(.{4})(?=.)/g, '$1-');
const KIND: Record<string, string> = { credit: 'Refund', adjust: 'Changed by hand', redeem: 'Spent', issue: 'Added' };

function StoreCreditApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [viewing, setViewing] = useState<string | null>(null);
  const [giving, setGiving] = useState(false);

  const load = useCallback(async (term?: string) => {
    try {
      setData(await rpc('commerce', 'list_store_credit', { p_search: term || null }));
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

  const cur = data?.currency || 'USD';
  const head = (
    <div className="page-head">
      <div>
        <h1>Store credit</h1>
        <p className="muted">Refund an order to store credit and the customer keeps the money to spend another time. What is not spent yet is owed to them, so it sits in Gift Cards Outstanding.</p>
      </div>
      {canEdit && data?.can_adjust && <button type="button" className="primary" onClick={() => setGiving(true)}>Give store credit</button>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Store credit didn’t load" message={error} onRetry={() => load(search)} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={5} columns={5} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <div className="stats">
        <div className="card"><div className="stat-label">Owed to customers</div><div className="stat-value">{amount(data.outstanding, cur)}</div><span className="muted">Not spent yet</span></div>
        <div className="card"><div className="stat-label">Given in all</div><div className="stat-value">{amount(data.credited, cur)}</div><span className="muted">Refunds and goodwill</span></div>
        <div className="card"><div className="stat-label">Customers with credit</div><div className="stat-value">{data.customers}</div><span className="muted">Balance above zero</span></div>
      </div>

      <section className="card">
        <div className={s.title} style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap', alignItems: 'center' }}>
          <h3 style={{ margin: 0 }}>Customers</h3>
          <input type="search" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Search name, email or code" aria-label="Search store credit" style={{ maxWidth: 260 }} />
        </div>
        {data.wallets.length === 0
          ? <EmptyState compact title={search ? 'No one matches' : 'No store credit yet'}
              line={search ? 'Try another name or code.' : 'On Orders, refund a sale and choose "Store credit for the customer".'} />
          : (
            <div className={`table-wrap ${s.hide3} ${s.hide4}`}>
              <table>
                <thead><tr><th>Customer</th><th>Code</th><th className="num">Given</th><th className="num">Spent</th><th className="num">Balance</th></tr></thead>
                <tbody>
                  {data.wallets.map((w: any) => (
                    <tr key={w.id} onClick={() => setViewing(w.customer_id)} style={{ cursor: 'pointer' }}>
                      <td><button type="button" className="link" onClick={() => setViewing(w.customer_id)}>{w.customer_name}</button>{w.email && <div className="muted small">{w.email}</div>}</td>
                      <td>{showCode(w.code)}</td>
                      <td className="num">{amount(w.credited, w.currency)}</td>
                      <td className="num">{amount(w.used, w.currency)}</td>
                      <td className="num"><strong>{amount(w.balance, w.currency)}</strong></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </section>

      {viewing && <CustomerCredit customerId={viewing} canEdit={canEdit} canAdjust={!!data.can_adjust} onClose={() => setViewing(null)} onChanged={() => load(search)} />}
      {giving && <GiveCredit currency={cur} onClose={() => setGiving(false)} onDone={(id) => { setGiving(false); setViewing(id); load(search); }} />}
    </div>
  );
}

function CustomerCredit({ customerId, canEdit, canAdjust, onClose, onChanged }: { customerId: string; canEdit: boolean; canAdjust: boolean; onClose: () => void; onChanged: () => void }) {
  const [info, setInfo] = useState<any>(null);
  const [orders, setOrders] = useState<any[]>([]);
  const [problem, setProblem] = useState('');
  const [mode, setMode] = useState<'' | 'adjust' | 'order'>('');
  const [form, setForm] = useState({ amount: '', note: '', order: '' });
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setInfo(await rpc('commerce', 'customer_store_credit', { p_customer: customerId }));
      // Open orders for this customer that still need paying
      const open = await rows('commerce', 'orders', (q) => q.eq('customer_id', customerId).is('paid_at', null)
        .in('status', ['new', 'packed', 'shipped']).not('invoice_id', 'is', null).order('created_at', { ascending: false }).limit(20));
      setOrders(open);
    } catch (err: any) {
      setProblem(err.message);
    }
  }, [customerId]);
  useEffect(() => { load(); }, [load]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        if (mode === 'adjust') {
          await rpc('commerce', 'adjust_store_credit', { p_customer: customerId, p_amount: Number(form.amount), p_note: form.note });
          toast.success(Number(form.amount) > 0 ? 'Store credit added' : 'Store credit taken off');
        } else {
          const r = await rpc('commerce', 'apply_store_credit_to_order', { p_order: form.order, p_amount: form.amount ? Number(form.amount) : null });
          toast.success(`Store credit used on order #${r.order_number}`, { detail: Number(r.still_owed) > 0 ? `${amount(r.still_owed, info.currency)} still to pay` : 'The order is paid' });
        }
        setMode(''); setForm({ amount: '', note: '', order: '' });
        await load();
        onChanged();
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };

  return (
    <Modal title={info ? `Store credit: ${info.customer_name}` : 'Store credit'} onClose={onClose}>
      {!info && !problem && <SkeletonTable rows={3} columns={3} />}
      {info && (
        <>
          <p style={{ marginTop: 0 }}><strong>{amount(info.balance, info.currency)}</strong> to spend{info.code && <> · code <strong>{showCode(info.code)}</strong></>}</p>
          {info.code && <p className="muted small">Give the customer this code. At the register, pick the customer and choose Use store credit. On the web shop, the code and their email check the balance.</p>}
          {canEdit && mode === '' && (
            <div className="row-actions" style={{ marginBottom: 12 }}>
              {Number(info.balance) > 0 && orders.length > 0 && <button type="button" onClick={() => { setMode('order'); setForm({ amount: '', note: '', order: orders[0].id }); }}>Pay an open order</button>}
              {canAdjust && <button type="button" onClick={() => setMode('adjust')}>Change balance</button>}
            </div>
          )}
          {mode !== '' && (
            <form onSubmit={submit} className="card" style={{ marginBottom: 12 }}>
              <div className="form-grid">
                {mode === 'order' ? (
                  <>
                    <label>Order
                      <select value={form.order} onChange={(e) => setForm({ ...form, order: e.target.value })}>
                        {orders.map((o) => <option key={o.id} value={o.id}>#{o.number} · {amount(o.total, o.currency)}</option>)}
                      </select>
                    </label>
                    <label>Amount<input type="number" min="0.01" step="0.01" value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} placeholder="Blank uses as much as it can" /></label>
                  </>
                ) : (
                  <>
                    <label>Amount<input type="number" step="0.01" required value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} placeholder="Use minus to take off" autoFocus /></label>
                    <label>Reason<input required maxLength={300} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} placeholder="e.g. sorry for the late delivery" /></label>
                  </>
                )}
              </div>
              {mode === 'adjust' && <p className="muted small">Credit given by hand is booked as an expense (Customer goodwill credit).</p>}
              <div className="form-actions">
                <button className="primary" disabled={busy}>{mode === 'order' ? 'Use store credit' : 'Save'}</button>
                <button type="button" onClick={() => setMode('')}>Cancel</button>
              </div>
            </form>
          )}
          {info.history.length === 0 ? <p className="muted">Nothing yet.</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>When</th><th>What</th><th className="num">Amount</th><th className="num">Balance</th></tr></thead>
                <tbody>
                  {info.history.map((row: any) => (
                    <tr key={row.id}>
                      <td>{new Date(row.created_at).toLocaleString()}</td>
                      <td className="wrap">{KIND[row.kind] || row.kind}{row.order_number ? ` · order #${row.order_number}` : ''}{row.note ? <div className="muted small">{row.note}</div> : null}</td>
                      <td className="num">{Number(row.amount) > 0 ? '+' : '−'}{amount(Math.abs(Number(row.amount)), info.currency)}</td>
                      <td className="num">{amount(row.balance_after, info.currency)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
      <ErrorNotice message={problem} />
      <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
    </Modal>
  );
}

function GiveCredit({ currency, onClose, onDone }: { currency: string; onClose: () => void; onDone: (customerId: string) => void }) {
  const [customer, setCustomer] = useState<any>(null);
  const [query, setQuery] = useState('');
  const [found, setFound] = useState<any[]>([]);
  const [form, setForm] = useState({ amount: '', note: '' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!query.trim()) { setFound([]); return; }
    const timer = setTimeout(() => {
      rpc('commerce', 'find_customers', { p_search: query }).then((list) => setFound(list || [])).catch(() => setFound([]));
    }, 250);
    return () => clearTimeout(timer);
  }, [query]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!customer) { setProblem('Choose the customer'); return; }
    return run(async () => {
      setProblem('');
      try {
        await rpc('commerce', 'adjust_store_credit', { p_customer: customer.id, p_amount: Number(form.amount), p_note: form.note });
        toast.success('Store credit added', { detail: `${amount(Number(form.amount), currency)} for ${customer.name}` });
        onDone(customer.id);
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };

  return (
    <Modal title="Give store credit" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Customer
            {customer
              ? <span>{customer.name} <button type="button" className="small" onClick={() => setCustomer(null)}>Change</button></span>
              : <input value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Search by name" autoFocus />}
          </label>
          <label>Amount ({currency})<input type="number" min="0.01" max="100000" step="0.01" required value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Reason<input required maxLength={300} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} placeholder="e.g. sorry for the late delivery" /></label>
        </div>
        {!customer && found.length > 0 && (
          <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: '8px 0', gap: 4 }}>
            {found.slice(0, 6).map((c) => <li key={c.id}><button type="button" className="small" onClick={() => { setCustomer(c); setQuery(''); }}>{c.name}{c.email ? ` · ${c.email}` : ''}</button></li>)}
          </ul>
        )}
        <p className="muted small">This is goodwill, so it is booked as an expense. To give back money the customer paid, refund the order to store credit instead.</p>
        <ErrorNotice message={problem} />
        <div className="form-actions"><button className="primary" disabled={busy}>Give credit</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
