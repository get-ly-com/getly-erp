import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import { DrawerActions, DrawerSection, Facts, PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import Modal from '@/components/Modal';
import { BudgetCheck, RequestPill, buyAccounts, call, ops, qty, useProcure } from '@/components/OpsKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import OrderLimitFields, { loadOrderLimits, saveOrderLimits, type OrderLimit } from '@/components/purchasing/OrderLimits';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';
import { PriceHistorySection, PriceNotes } from '@/components/PriceHistory';
import { BuyingHints, BuyingPolicyFields, BuyingPolicyState, NeedBox, RequestLine, loadBuyingPolicy, saveBuyingPolicy } from '@/components/GuidedBuying';

export default function Requests() {
  return <AppShell><RequestsApp /></AppShell>;
}

type Filter = 'mine' | 'pending' | 'approved' | 'all';

function RequestsApp() {
  const router = useRouter();
  const account = useAccount();
  const { data, error, reload } = useProcure<any>('request_overview');
  const [items, setItems] = useState<any[]>([]);
  const [vendors, setVendors] = useState<any[]>([]);
  const [accounts, setAccounts] = useState<any[]>([]);
  const [centers, setCenters] = useState<any[]>([]);
  const [filter, setFilter] = useState<Filter>('pending');
  const [form, setForm] = useState<any>(null);
  const [openId, setOpenId] = useState<string | null>(null);
  const [rules, setRules] = useState(false);
  const [search, setSearch] = useState('');

  useEffect(() => {
    Promise.all([
      api.get('/api/inventory/items').catch(() => []),
      api.get('/api/accounting/vendors').catch(() => []),
      api.get('/api/accounting/accounts').catch(() => []),
      api.get('/api/accounting/cost-centers').catch(() => [])
    ]).then(([itemRows, vendorRows, accountRows, centerRows]) => {
      setItems(itemRows);
      setVendors(vendorRows.filter((vendor: any) => vendor.is_active !== false));
      setAccounts(buyAccounts(accountRows));
      setCenters(centerRows.filter((center: any) => center.is_active !== false));
    });
  }, []);

  useEffect(() => {
    if (router.query.open && typeof router.query.open === 'string') setOpenId(router.query.open);
  }, [router.query.open]);

  const role = data?.role || account?.role;
  const canApprove = (row: any) => row.status === 'pending' && (row.needs === 'owner' ? role === 'owner' : ['owner', 'admin'].includes(role));
  const requests: any[] = data?.requests || [];
  const q = search.trim().toLowerCase();
  const shown = requests.filter((row) => (!q || `${row.title} ${row.number} ${row.requested_by_name || ''}`.toLowerCase().includes(q)) && (
    filter === 'all' ? true
      : filter === 'mine' ? row.requested_by === data?.me
        : filter === 'pending' ? row.status === 'pending' || row.status === 'draft' || row.status === 'rejected'
          : row.status === 'approved'));
  const open = requests.find((row) => row.id === openId) || null;

  const stats = useMemo(() => ({
    waiting: requests.filter((row) => canApprove(row)).length,
    approved: requests.filter((row) => row.status === 'approved'),
    over: requests.filter((row) => row.over_budget && ['pending', 'approved', 'draft'].includes(row.status)).length,
    month: requests.filter((row) => row.status !== 'cancelled' && row.status !== 'rejected' && String(row.created_at).slice(0, 7) === today().slice(0, 7))
      .reduce((sum, row) => sum + Number(row.total), 0)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }), [requests, role]);

  const newRequest = () => setForm({ title: '', needed_by: '', cost_center_id: '', notes: '', lines: [{ item_id: '', description: '', account_id: '', quantity: '1', est_price: '', vendor_id: '' }] });
  const requestFor = (title: string, line: RequestLine) => setForm({ title: title.slice(0, 120), needed_by: '', cost_center_id: '', notes: '', lines: [line] });
  const manager = ['owner', 'admin'].includes(role);
  const lateNeeds = requests.filter((row) => row.needed_by && row.needed_by < today() && ['draft', 'pending', 'approved'].includes(row.status)).length;
  const openCount = requests.filter((row) => ['pending', 'draft', 'rejected'].includes(row.status)).length;
  const mineCount = requests.filter((row) => row.requested_by === data?.me).length;
  const openRow = (id: string) => setOpenId(id);

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Purchase requests" line="Ask for what you need. The budget is checked as you type, and approval follows the company's rules.">
        {manager && <button type="button" onClick={() => setRules(true)}>Buying rules</button>}
        <button type="button" className="primary" onClick={newRequest}>New request</button>
      </PageHead>
      <InventoryNav />

      <ErrorNotice title="Could not load requests" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${shown.length} ${shown.length === 1 ? 'request' : 'requests'} shown` : 'Loading requests'}</p>
      {!data ? <SkeletonStats count={4} /> : (
        <>
          <Attention clear="Nothing is waiting for a decision." points={[
            stats.waiting > 0 && { label: `${stats.waiting} waiting for your decision`, action: 'Show', onClick: () => setFilter('pending') },
            stats.over > 0 && { label: `${stats.over} open ${stats.over === 1 ? 'request is' : 'requests are'} over budget` },
            lateNeeds > 0 && { label: `${lateNeeds} past the date they were needed by, not ordered yet` },
            stats.approved.length > 0 && { label: `${stats.approved.length} approved, still to order`, action: 'Show', onClick: () => setFilter('approved') }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Waiting for you" value={stats.waiting} tone={stats.waiting ? 'warn' : 'good'} note={stats.waiting ? 'Ready for your decision' : 'Nothing to decide'} />
            <Stat label="Approved, not ordered" value={stats.approved.length} note={money(stats.approved.reduce((sum, row) => sum + Number(row.total), 0))} />
            <Stat label="Over budget" value={stats.over} tone={stats.over ? 'bad' : undefined} note="open requests" />
            <Stat label="Asked for this month" value={money(stats.month)} note="before tax" />
          </div>
        </>
      )}

      {data && (
        <div className={ops.callout}>
          <p>
            {data.rules.length === 0 ? 'Every request needs an owner or admin to approve it.' : (
              <>Requests under {money(data.rules[0].min_amount)} are approved on their own. {data.rules.map((rule: any) =>
                `From ${money(rule.min_amount)}, ${rule.approver === 'owner' ? 'the owner' : 'an owner or admin'} approves.`).join(' ')}</>
            )}{' '}
            Approved requests become purchase orders, either straight away or after you compare quotes.
          </p>
        </div>
      )}

      <NeedBox onPick={requestFor} />

      <div className={styles.toolbar}>
        <SearchBox value={search} onChange={setSearch} label="Search requests" placeholder="Title, number or who asked" />
        <Segmented<Filter> label="Show" value={filter} onChange={setFilter} options={[
          { value: 'pending', label: `Open ${openCount}` },
          { value: 'approved', label: `Approved ${stats.approved.length}` },
          { value: 'mine', label: `Mine ${mineCount}` },
          { value: 'all', label: `All ${requests.length}` }
        ]} />
      </div>

      {!data ? <SkeletonTable rows={5} columns={6} /> : shown.length === 0 ? (
        <div className="card">
          {q ? (
            <EmptyState compact icon="search" title="No requests match" line="Try another word, or clear the search."
              action={{ label: 'Clear filters', onClick: () => { setSearch(''); setFilter('all'); } }} />
          ) : (
          <EmptyState icon="quote" title={filter === 'pending' ? 'Nothing waiting' : 'No requests here'}
            tone={filter === 'pending' && requests.length ? 'done' : 'plain'}
            line={requests.length ? 'Every request has been decided. Time is yours again.' : 'Ask for stock, supplies or a service. It goes to the right person to approve.'}
            action={{ label: 'New request', onClick: newRequest }} secondary={filter !== 'all' && requests.length ? { label: 'Show all', onClick: () => setFilter('all') } : undefined} />
          )}
        </div>
      ) : (
        <div className={`card table-wrap ${ops.clickRow}`}>
          <table>
            <thead><tr><th>Request</th><th className={styles.hideSm}>Asked by</th><th className={styles.hideSm}>Needed by</th><th className="num">Total</th><th>Status</th><th className={styles.hideMd}>Next</th></tr></thead>
            <tbody>
              {shown.map((row) => (
                <tr key={row.id} tabIndex={0} aria-label={`Open ${row.number}: ${row.title}`} onClick={() => openRow(row.id)} onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); openRow(row.id); } }}>
                  <td className="wrap"><span className={ops.title}>{row.title}</span><span className={ops.sub}><span className={ops.ref}>{row.number}</span> · {row.lines.length} {row.lines.length === 1 ? 'line' : 'lines'}</span></td>
                  <td className={styles.hideSm}>{row.requested_by_name || <span className="muted">Someone</span>}</td>
                  <td className={styles.hideSm}>{row.needed_by ? formatDate(row.needed_by) : <span className="muted">Any time</span>}</td>
                  <td className="num">{money(row.total)}</td>
                  <td>
                    <div className={ops.row}>
                      <RequestPill status={row.status} />
                      {row.over_budget && <span className="badge overdue">Over budget</span>}
                    </div>
                  </td>
                  <td className={`wrap small ${styles.hideMd}`}>{nextStep(row, canApprove(row))}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      <RequestDrawer row={open} vendors={vendors} canApprove={open ? canApprove(open) : false}
        onClose={() => { setOpenId(null); if (router.query.open) router.replace('/dashboard/inventory/requests', undefined, { shallow: true }); }}
        onEdit={(row) => { setOpenId(null); setForm({ ...row, needed_by: row.needed_by || '', cost_center_id: row.cost_center_id || '', notes: row.notes || '',
          lines: row.lines.map((line: any) => ({ ...line, item_id: line.item_id || '', vendor_id: line.vendor_id || '', quantity: String(line.quantity), est_price: String(Number(line.est_price)) })) }); }}
        onChanged={reload} />

      {form && (
        <RequestForm initial={form} items={items} vendors={vendors} accounts={accounts} centers={centers}
          onClose={() => setForm(null)} onSaved={async (id) => { await reload(); setForm(null); setOpenId(id); }} />
      )}
      {rules && data && <RulesForm rules={data.rules} settings={data.settings} vendors={vendors} accounts={accounts} items={items} onClose={() => setRules(false)} onSaved={reload} />}
    </div>
  );
}

const nextStep = (row: any, mine: boolean) => {
  if (row.status === 'draft') return 'Send it for approval';
  if (row.status === 'rejected') return 'Change it and send again';
  if (row.status === 'pending') return mine ? <strong>Your decision</strong> : `Waiting for ${row.needs === 'owner' ? 'the owner' : 'an owner or admin'}`;
  if (row.status === 'approved') return row.rfq ? `${row.rfq.quotes} of ${row.rfq.number} quotes in` : 'Order it or ask for quotes';
  if (row.status === 'ordered') return row.po_number ? `On ${row.po_number}` : 'Ordered';
  return '';
};

function RequestDrawer({ row, vendors, canApprove, onClose, onEdit, onChanged }: {
  row: any; vendors: any[]; canApprove: boolean; onClose: () => void; onEdit: (row: any) => void; onChanged: () => Promise<void>;
}) {
  const router = useRouter();
  const [budget, setBudget] = useState<any[]>([]);
  const [ordering, setOrdering] = useState(false);
  const [quoting, setQuoting] = useState(false);
  const [error, setError] = useState('');
  const [blankets, setBlankets] = useState<any[]>([]);
  const { busy, run } = useSubmit();

  // Agreements in force that cover this request's stock items, so it can be called off instead of ordered
  useEffect(() => {
    setBlankets([]);
    if (!row || row.status !== 'approved' || row.po_id || row.rfq) return;
    const ids = Array.from(new Set(row.lines.map((line: any) => line.item_id).filter(Boolean)));
    if (!ids.length) return;
    call<any[]>('blanket_for_items', { p_items: ids }).then((found) => {
      const byOrder = new Map<string, any>();
      (found || []).forEach((hit: any) => {
        const order = byOrder.get(hit.order_id) || { id: hit.order_id, number: hit.number, hits: [] as any[] };
        if (!order.hits.some((h: any) => h.item_id === hit.item_id)) order.hits.push(hit);
        byOrder.set(hit.order_id, order);
      });
      setBlankets(Array.from(byOrder.values()).map((order) => {
        const lines = row.lines.map((line: any) => ({ line, hit: order.hits.find((h: any) => h.item_id === line.item_id) }));
        const all = lines.every((x: any) => x.hit && (x.hit.remaining_qty === null || Number(x.hit.remaining_qty) >= Number(x.line.quantity)));
        return { ...order, all, price: order.hits[0].agreed_price, calloff: all ? lines.map((x: any) => ({ line_id: x.hit.line_id, quantity: x.line.quantity })) : null };
      }));
    }).catch(() => setBlankets([]));
  }, [row?.id, row?.status, row?.po_id]);

  useEffect(() => {
    setError('');
    setBudget([]);
    if (!row || !['draft', 'pending', 'approved', 'rejected'].includes(row.status)) return;
    call('budget_check', {
      p_lines: row.lines.map((line: any) => ({ account_id: line.account_id, quantity: line.quantity, est_price: line.est_price })),
      p_month: row.needed_by || today(), p_exclude: row.id
    }).then(setBudget).catch(() => setBudget([]));
  }, [row?.id, row?.status]);

  const act = (task: () => Promise<unknown>, title: string, detail?: string) => run(async () => {
    try {
      await task();
      await onChanged();
      toast.success(title, { detail });
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  });

  const reject = () => {
    const note = window.prompt('Why are you turning this down? Whoever asked will see your note.');
    if (note !== null) act(() => call('decide_request', { p_request: row.id, p_approve: false, p_note: note }), 'Request turned down', `${row.number} went back to ${row.requested_by_name || 'whoever asked'}`);
  };

  const supplier = row && (row.lines.find((line: any) => line.vendor_id)?.vendor_id || '');

  return (
    <Drawer open={!!row} title={row?.title} subtitle={row && <span><span className={ops.ref}>{row.number}</span> · {row.requested_by_name || 'Someone'} · {formatDate(row.created_at)}</span>}
      onClose={onClose} width={620}
      footer={row && (
        <DrawerActions>
          {row.status === 'draft' || row.status === 'rejected' ? (
            <>
              <button className="primary" disabled={busy} onClick={() => act(async () => {
                const result = await call('submit_request', { p_request: row.id });
                if (result.status === 'approved') toast.info('Approved on its own', { detail: 'It is under the lowest approval limit' });
              }, 'Sent for approval', row.number)}>Send for approval</button>
              <button onClick={() => onEdit(row)}>Edit</button>
              {row.status === 'draft' && <button className="danger" disabled={busy} onClick={async () => (await confirmDialog(`Delete ${row.number}?`)) && act(() => call('delete_request', { p_request: row.id }), 'Request deleted').then(onClose)}>Delete</button>}
            </>
          ) : null}
          {canApprove && (
            <>
              <button className="primary" disabled={busy} onClick={() => act(() => call('decide_request', { p_request: row.id, p_approve: true, p_note: null }), 'Request approved', `${row.number} can be ordered now`)}>Approve</button>
              <button className="danger" disabled={busy} onClick={reject}>Turn down</button>
            </>
          )}
          {row.status === 'approved' && !row.rfq && (
            <>
              <button className="primary" onClick={() => setOrdering(true)}>Order now</button>
              <button onClick={() => setQuoting(true)}>Ask for quotes</button>
            </>
          )}
          {row.status === 'approved' && row.rfq && <Link className="button primary" href={`/dashboard/inventory/quotes?open=${row.rfq.id}`}>Compare quotes</Link>}
          {row.status === 'ordered' && row.po_id && <Link className="button" href="/dashboard/accounting/purchase-orders">Open {row.po_number}</Link>}
          {['pending', 'approved'].includes(row.status) && (
            <button className="ghost" disabled={busy} onClick={async () => (await confirmDialog(`Cancel ${row.number}?`)) && act(() => call('cancel_request', { p_request: row.id }), 'Request cancelled')}>Cancel request</button>
          )}
        </DrawerActions>
      )}>
      {row && (
        <>
          <div className={ops.row} style={{ marginBottom: 'var(--s-4)' }}>
            <RequestPill status={row.status} />
            {row.over_budget && <span className="badge overdue">Over budget</span>}
            {row.source === 'replenishment' && <span className="badge new">From the plan</span>}
          </div>
          <ErrorNotice message={error} />
          {blankets.map((b) => (
            <p key={b.id} className="muted small" style={{ marginBottom: 'var(--s-3)' }}>
              {b.hits.length === 1 ? `Covered by ${b.number} at ${Number(b.price).toFixed(2)}` : `${b.hits.length} items covered by ${b.number}`},{' '}
              {b.all
                ? <button type="button" className="link" disabled={busy} onClick={() => act(() => call('create_calloff', { p_id: b.id, p_data: { request_id: row.id, lines: b.calloff } }), 'Called off', `${row.number} is on ${b.number} now`)}>call it off</button>
                : <Link href={`/dashboard/inventory/blanket-orders?open=${b.id}`}>call it off</Link>}
            </p>
          ))}
          <Facts items={[
            ['Total', <strong key="t">{money(row.total)}</strong>],
            ['Needed by', row.needed_by ? formatDate(row.needed_by) : 'Any time'],
            ['Cost centre', row.cost_center],
            ['Approval', row.status === 'pending' ? `Needs ${row.needs === 'owner' ? 'the owner' : 'an owner or admin'}` : row.decided_at ? `${row.decided_by_name || 'Approved on its own'} on ${formatDate(row.decided_at)}` : null],
            ['Note from approver', row.decision_note],
            ['Order', row.po_number],
            ['Notes', row.notes]
          ]} />
          <DrawerSection title="What's needed">
            <div className="table-wrap">
              <table>
                <thead><tr><th>Item</th><th className="num">Qty</th><th className="num">Each</th><th className="num">Total</th></tr></thead>
                <tbody>
                  {row.lines.map((line: any) => (
                    <tr key={line.id}>
                      <td className="wrap">{line.description}<span className={ops.sub}>{line.account}{line.vendor ? ` · ${line.vendor}` : ''}</span></td>
                      <td className="num">{qty(line.quantity)} {line.unit && <span className="muted">{line.unit}</span>}</td>
                      <td className="num">{money(line.est_price)}</td>
                      <td className="num">{money(line.amount)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </DrawerSection>
          {['draft', 'pending', 'approved', 'rejected'].includes(row.status) && <PriceHistorySection lines={row.lines} />}
          {budget.length > 0 && (
            <DrawerSection title={`Budget for ${new Date(`${(row.needed_by || today()).slice(0, 7)}-01T00:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' })}`}>
              <BudgetCheck rows={budget} />
              <p className="muted small" style={{ marginTop: 8 }}>Budgets are set per account in Accounting, for the whole company. The cost centre goes onto the order.</p>
            </DrawerSection>
          )}
          {ordering && (
            <OrderForm row={row} vendors={vendors} supplier={supplier} onClose={() => setOrdering(false)}
              onDone={async (result) => { setOrdering(false); await onChanged(); toast.success(`${result.po_number} made`, { detail: 'It is approved already, because the request was', action: { label: 'Receive goods', onClick: () => router.push('/dashboard/inventory/receiving') } }); }} />
          )}
          {quoting && (
            <QuoteAskForm row={row} vendors={vendors} supplier={supplier} onClose={() => setQuoting(false)}
              onDone={async (id) => { setQuoting(false); await onChanged(); router.push(`/dashboard/inventory/quotes?open=${id}`); }} />
          )}
        </>
      )}
    </Drawer>
  );
}

function OrderForm({ row, vendors, supplier, onClose, onDone }: { row: any; vendors: any[]; supplier: string; onClose: () => void; onDone: (result: any) => void }) {
  const [vendor, setVendor] = useState(supplier);
  const [expected, setExpected] = useState(row.needed_by || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        onDone(await call('order_request', { p_request: row.id, p_vendor: vendor, p_expected: expected || null }));
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Order ${row.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Supplier
            <select required value={vendor} onChange={(e) => setVendor(e.target.value)}>
              <option value="">Choose…</option>
              {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
            </select>
          </label>
          <label>Expected by<input type="date" value={expected} onChange={(e) => setExpected(e.target.value)} /></label>
        </div>
        <p className="muted small">The purchase order uses the estimated prices ({money(row.total)} before tax) and is approved already, because the request was.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Make the purchase order</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function QuoteAskForm({ row, vendors, supplier, onClose, onDone }: { row: any; vendors: any[]; supplier: string; onClose: () => void; onDone: (id: string) => void }) {
  const [chosen, setChosen] = useState<string[]>(supplier ? [supplier] : []);
  const [due, setDue] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const toggle = (id: string) => setChosen(chosen.includes(id) ? chosen.filter((x) => x !== id) : [...chosen, id]);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        onDone(await call('create_rfq', { p_data: { request_id: row.id, due_date: due || null, vendors: chosen } }));
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Ask suppliers for quotes" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">Choose who to ask. Next, open Quotes and choose Email suppliers: each one gets a private link to send their prices. You can also enter prices yourself.</p>
        <div className="stack" style={{ gap: 6 }}>
          {vendors.map((v) => (
            <label key={v.id} className={ops.row} style={{ fontWeight: 400 }}>
              <input type="checkbox" style={{ width: 'auto' }} checked={chosen.includes(v.id)} onChange={() => toggle(v.id)} />
              {v.name} {v.email && <span className="muted small">{v.email}</span>}
            </label>
          ))}
        </div>
        <div className="form-grid" style={{ marginTop: 'var(--s-3)' }}>
          <label>Quotes due by<input type="date" value={due} onChange={(e) => setDue(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || chosen.length === 0}>Ask {chosen.length || ''} {chosen.length === 1 ? 'supplier' : 'suppliers'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

const blankLine = { item_id: '', description: '', account_id: '', quantity: '1', est_price: '', vendor_id: '' };

function RequestForm({ initial, items, vendors, accounts, centers, onClose, onSaved }: {
  initial: any; items: any[]; vendors: any[]; accounts: any[]; centers: any[]; onClose: () => void; onSaved: (id: string) => void;
}) {
  const [form, setForm] = useState<any>(initial);
  const [budget, setBudget] = useState<any[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (field: string, value: unknown) => setForm((current: any) => ({ ...current, [field]: value }));
  const setLine = (index: number, changes: any) => set('lines', form.lines.map((line: any, i: number) => (i === index ? { ...line, ...changes } : line)));
  const total = form.lines.reduce((sum: number, line: any) => sum + Number(line.quantity || 0) * Number(line.est_price || 0), 0);

  // The budget check follows the form, a moment after typing stops
  const signature = JSON.stringify([form.needed_by, form.lines.map((line: any) => [line.item_id, line.account_id, line.quantity, line.est_price])]);
  useEffect(() => {
    const timer = setTimeout(() => {
      call('budget_check', { p_lines: form.lines, p_month: form.needed_by || today(), p_exclude: form.id || null })
        .then(setBudget).catch(() => setBudget([]));
    }, 350);
    return () => clearTimeout(timer);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [signature]);

  const pickItem = (index: number, itemId: string) => {
    const item = items.find((row) => row.id === itemId);
    setLine(index, { item_id: itemId, account_id: '', description: item ? '' : form.lines[index].description,
      est_price: item && !form.lines[index].est_price ? String(Number(item.avg_cost) || '') : form.lines[index].est_price,
      vendor_id: item?.vendor_id || form.lines[index].vendor_id });
  };

  const submit = (event: FormEvent, send: boolean) => {
    event.preventDefault();
    run(async () => {
      try {
        const id = await call<string>('save_request', { p_request: form.id || null, p_data: {
          title: form.title, needed_by: form.needed_by, cost_center_id: form.cost_center_id, notes: form.notes,
          lines: form.lines.map((line: any) => ({ item_id: line.item_id, description: line.description, account_id: line.account_id,
            quantity: line.quantity, est_price: line.est_price || '0', vendor_id: line.vendor_id }))
        } });
        if (send) {
          const result = await call('submit_request', { p_request: id });
          toast.success(result.status === 'approved' ? 'Request approved' : 'Sent for approval',
            { detail: result.status === 'approved' ? 'It is under the lowest approval limit, so you can order it now' : `Waiting for ${result.needs === 'owner' ? 'the owner' : 'an owner or admin'}` });
        } else {
          toast.success('Request saved', { detail: 'It stays a draft until you send it' });
        }
        onSaved(id);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const over = budget.some((row) => row.over);

  return (
    <Modal title={form.id ? `Edit ${form.number}` : 'New purchase request'} onClose={onClose}>
      <form onSubmit={(e) => submit(e, true)}>
        <div className="form-grid">
          <label>What is it for<input required maxLength={120} placeholder="e.g. Coffee for the winter rush" value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
          <label>Needed by<input type="date" value={form.needed_by} onChange={(e) => set('needed_by', e.target.value)} /></label>
          <label>Cost centre
            <select value={form.cost_center_id} onChange={(e) => set('cost_center_id', e.target.value)}>
              <option value="">None</option>
              {centers.map((center) => <option key={center.id} value={center.id}>{center.code} {center.name}</option>)}
            </select>
          </label>
        </div>
        <div className={ops.lines}>
          <div className={`${ops.line} ${ops.lineHead}`}><span>Item or description</span><span>Account</span><span>Qty</span><span>Price each</span><span>Supplier</span><span /></div>
          {form.lines.map((line: any, index: number) => (
            <div key={index} className={ops.line}>
              <div className="stack" style={{ gap: 4 }}>
                <select aria-label="Item" value={line.item_id} onChange={(e) => pickItem(index, e.target.value)}>
                  <option value="">Something else (not a stock item)</option>
                  {items.map((item) => <option key={item.id} value={item.id}>{item.name} ({item.sku})</option>)}
                </select>
                {!line.item_id && <input aria-label="Description" required placeholder="Describe it" value={line.description} onChange={(e) => setLine(index, { description: e.target.value })} />}
              </div>
              {line.item_id ? <span className="muted small">1400 Inventory</span> : (
                <select aria-label="Account" required value={line.account_id} onChange={(e) => setLine(index, { account_id: e.target.value })}>
                  <option value="">Account…</option>
                  {accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
                </select>
              )}
              <input aria-label="Quantity" required type="number" min={line.item_id ? '1' : '0.01'} step={line.item_id ? '1' : '0.01'} value={line.quantity} onChange={(e) => setLine(index, { quantity: e.target.value })} />
              <input aria-label="Estimated price each" type="number" min="0" step="0.0001" placeholder="0.00" value={line.est_price} onChange={(e) => setLine(index, { est_price: e.target.value })} />
              <select aria-label="Supplier" value={line.vendor_id} onChange={(e) => setLine(index, { vendor_id: e.target.value })}>
                <option value="">Any supplier</option>
                {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
              </select>
              <button type="button" className="icon-button" aria-label="Remove line" disabled={form.lines.length === 1}
                onClick={() => set('lines', form.lines.filter((_: any, i: number) => i !== index))}>×</button>
            </div>
          ))}
          <div><button type="button" className="link" onClick={() => set('lines', [...form.lines, { ...blankLine }])}>+ Add a line</button></div>
        </div>
        <PriceNotes lines={form.lines} items={items} />
        <BuyingHints lines={form.lines} onFix={(index, fix) => setLine(index, fix)} />
        <div className={ops.spread}>
          <span className="muted">Estimated total</span>
          <strong style={{ fontSize: 'var(--text-lg)' }}>{money(total)}</strong>
        </div>
        {budget.length > 0 && (
          <div className={`${ops.callout} ${over ? ops.danger : ''}`} style={{ margin: 'var(--s-3) 0' }}>
            <p style={{ marginBottom: 8 }}><strong>{over ? 'This goes over budget' : 'Budget check'}</strong>{over ? '. You can still send it; the approver will see it.' : ''}</p>
            <BudgetCheck rows={budget} />
          </div>
        )}
        <label>Notes<textarea rows={2} maxLength={1000} value={form.notes} onChange={(e) => set('notes', e.target.value)} placeholder="Anything the approver should know" /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Send for approval</button>
          <button type="button" disabled={busy} onClick={(e) => submit(e as unknown as FormEvent, false)}>Save as draft</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function RulesForm({ rules, settings, vendors, accounts, items, onClose, onSaved }: {
  rules: any[]; settings: any; vendors: any[]; accounts: any[]; items: any[]; onClose: () => void; onSaved: () => Promise<void>;
}) {
  const [policy, setPolicy] = useState<BuyingPolicyState | null>(null);
  useEffect(() => { loadBuyingPolicy().then(setPolicy); }, []);
  const [rows, setRows] = useState<any[]>(rules.length ? rules.map((rule) => ({ ...rule, min_amount: String(Number(rule.min_amount)) })) : [{ min_amount: '0', approver: 'manager' }]);
  const [tol, setTol] = useState({ price: String(Number(settings.price_tolerance_pct)), qty: String(Number(settings.qty_tolerance_pct)), hold: settings.hold_bills });
  const [limits, setLimits] = useState<OrderLimit[] | null>(null);
  const [error, setError] = useState('');
  useEffect(() => { loadOrderLimits().then(setLimits).catch((err: any) => setError(err.message)); }, []);
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        if (limits) await saveOrderLimits(limits);
        await call('save_approval_rules', { p_rules: rows.filter((row) => row.min_amount !== '') });
        await call('save_settings', { p_data: { price_tolerance_pct: tol.price, qty_tolerance_pct: tol.qty, hold_bills: tol.hold } });
        if (policy) await saveBuyingPolicy(policy);
        await onSaved();
        toast.success('Rules saved');
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const sorted = [...rows].map((row, index) => ({ ...row, index })).sort((a, b) => Number(a.min_amount) - Number(b.min_amount));
  return (
    <Modal title="Buying rules and matching" onClose={onClose}>
      <form onSubmit={submit}>
        <h3 className="small" style={{ margin: '0 0 8px' }}>Who approves purchase requests</h3>
        <div className="stack" style={{ gap: 8 }}>
          {sorted.map((row) => (
            <div key={row.index} className={ops.row}>
              <span>From</span>
              <input aria-label="From amount" type="number" min="0" step="0.01" style={{ width: 120 }} value={row.min_amount}
                onChange={(e) => setRows(rows.map((r, i) => (i === row.index ? { ...r, min_amount: e.target.value } : r)))} />
              <select aria-label="Who approves" value={row.approver} onChange={(e) => setRows(rows.map((r, i) => (i === row.index ? { ...r, approver: e.target.value } : r)))}>
                <option value="manager">an owner or admin approves</option>
                <option value="owner">only the owner approves</option>
              </select>
              <button type="button" className="icon-button" aria-label="Remove rule" onClick={() => setRows(rows.filter((_, i) => i !== row.index))}>×</button>
            </div>
          ))}
          <div><button type="button" className="link" onClick={() => setRows([...rows, { min_amount: '', approver: 'manager' }])}>+ Add a limit</button></div>
        </div>
        <p className="muted small">Requests below the lowest amount are approved on their own. With no rules, an owner or admin approves everything. Nobody approves their own request if someone else can.</p>
        {limits && <OrderLimitFields value={limits} onChange={setLimits} />}
        {policy && <BuyingPolicyFields value={policy} onChange={setPolicy} vendors={vendors} accounts={accounts} items={items} />}
        <h3 className="small" style={{ margin: 'var(--s-4) 0 8px' }}>Three-way match</h3>
        <div className="form-grid">
          <label>Price tolerance (%)<input type="number" min="0" max="100" step="0.1" value={tol.price} onChange={(e) => setTol({ ...tol, price: e.target.value })} /></label>
          <label>Quantity tolerance (%)<input type="number" min="0" max="100" step="0.1" value={tol.qty} onChange={(e) => setTol({ ...tol, qty: e.target.value })} /></label>
        </div>
        <label className={ops.row} style={{ fontWeight: 400 }}>
          <input type="checkbox" style={{ width: 'auto' }} checked={tol.hold} onChange={(e) => setTol({ ...tol, hold: e.target.checked })} />
          Hold bills that don't match their order and what was received
        </label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save rules</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
