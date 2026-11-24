import { useEffect, useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { Attention } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import { inv, useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function LandedCosts() {
  return <AppShell><LandedApp /></AppShell>;
}

const METHODS = [
  { key: 'value', label: 'By value', line: 'Dearer lines carry more. Best for duty and insurance.' },
  { key: 'quantity', label: 'By quantity', line: 'Every unit carries the same.' },
  { key: 'weight', label: 'By weight', line: 'Heavier lines carry more. Best for freight.' }
];

function LandedApp() {
  const { data, error, reload } = useRpc<any>('inventory', 'landed_cost_overview');
  const [receipt, setReceipt] = useState('');
  const [show, setShow] = useState<'none' | 'all'>('none');
  const receipts: any[] = data?.receipts || [];
  const unspread = receipts.filter((r) => !Number(r.spread));
  const listed = show === 'none' ? unspread : receipts;
  const recentTotal = (data?.recent || []).reduce((n: number, r: any) => n + Number(r.total || 0), 0);

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Landed costs" line="Spread freight, duty and insurance from supplier bills over the goods they brought in, so each item's cost is what it really cost you." />
      <InventoryNav />
      <ErrorNotice title="Could not load landed costs" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${listed.length} receipts to choose from` : 'Loading receipts'}</p>
      {!data ? <SkeletonTable rows={4} columns={4} /> : data.receipts.length === 0 ? (
        <EmptyState icon="inventory" title="Nothing received yet" line="Receive a purchase order in Goods in, then spread its freight and duty here." action={{ label: 'Go to goods in', href: '/dashboard/inventory/receiving' }} />
      ) : (
        <>
          <Attention clear="Every receipt has its freight and duty spread." points={[
            unspread.length > 0 && { label: `${unspread.length} ${unspread.length === 1 ? 'receipt has' : 'receipts have'} no landed cost yet, so those items may look cheaper than they were`, action: 'Pick one', onClick: () => { setShow('none'); setReceipt(unspread[0].id); } }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Receipts not costed" value={unspread.length} tone={unspread.length ? 'warn' : 'good'} note={`of ${receipts.length} received`} />
            <Stat label="Spread recently" value={money(recentTotal)} note={`${(data.recent || []).length} postings`} />
          </div>
          <section className="card">
            <Segmented label="Receipts" value={show} onChange={setShow} options={[
              { value: 'none', label: `Not costed ${unspread.length}` },
              { value: 'all', label: `All ${receipts.length}` }
            ]} />
            <label style={{ marginTop: 'var(--s-3)' }}>Receipt to spread costs over
              <select value={receipt} onChange={(e) => setReceipt(e.target.value)}>
                <option value="">Choose a receipt</option>
                {(listed.some((r) => r.id === receipt) ? listed : [...listed, ...receipts.filter((r) => r.id === receipt)]).map((r: any) => (
                  <option key={r.id} value={r.id}>
                    Receipt {r.number} · {formatDate(r.received_on)}{r.po_number ? ` · ${r.po_number}` : ''}{r.vendor ? ` · ${r.vendor}` : ''}{Number(r.spread) ? ` · ${money(r.spread)} spread` : ''}
                  </option>
                ))}
              </select>
            </label>
            {!data.can_post && <p className="muted small">Only owners and admins can post landed costs, because they change the books.</p>}
          </section>
          {receipt && <Spread key={receipt} receipt={receipt} canPost={data.can_post} onDone={reload} />}
          {data.recent.length > 0 && (
            <section className="card">
              <h2 style={{ marginTop: 0 }}>Recently spread</h2>
              <div className="table-wrap">
                <table>
                  <thead><tr><th className={styles.hideSm}>#</th><th>Receipt</th><th className={styles.hideSm}>Date</th><th className={styles.hideMd}>Method</th><th className="num">Total</th><th className={`num ${styles.hideSm}`}>Into stock</th><th className={`num ${styles.hideSm}`}>To cost of sales</th></tr></thead>
                  <tbody>
                    {data.recent.map((r: any) => (
                      <tr key={r.id}>
                        <td className={styles.hideSm}>{r.number}</td><td>Receipt {r.receipt_number}</td><td className={styles.hideSm}>{formatDate(r.date)}</td><td className={styles.hideMd}>{r.method}</td>
                        <td className="num">{money(r.total)}</td><td className={`num ${styles.hideSm}`}>{money(r.to_stock)}</td><td className={`num ${styles.hideSm}`}>{money(r.to_cost_of_sales)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          )}
        </>
      )}
    </div>
  );
}

function Spread({ receipt, canPost, onDone }: { receipt: string; canPost: boolean; onDone: () => void }) {
  const { data, error, reload } = useRpc<any>('inventory', 'landed_cost_sources', { p_receipt: receipt });
  const [method, setMethod] = useState('value');
  const [picked, setPicked] = useState<string[]>([]);
  const [weights, setWeights] = useState<Record<string, string>>({});
  const [date, setDate] = useState(today());
  const [confirming, setConfirming] = useState(false);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (data) setWeights(Object.fromEntries(data.lines.map((l: any) => [l.item_id, l.weight_kg == null ? '' : String(l.weight_kg)])));
  }, [data]);

  const keyOf = (c: any) => `${c.bill_id}:${c.line_no}`;
  const charges: any[] = data?.charges || [];
  const total = charges.filter((c) => picked.includes(keyOf(c))).reduce((s, c) => s + Number(c.amount), 0);

  // The same split the database makes, shown before posting
  const preview = useMemo(() => {
    if (!data) return [];
    const basis = (l: any) => method === 'value' ? Number(l.value) : method === 'quantity' ? Number(l.quantity) : Number(l.quantity) * Number(weights[l.item_id] || 0);
    const sum = data.lines.reduce((s: number, l: any) => s + basis(l), 0);
    return data.lines.map((l: any) => {
      const share = sum > 0 ? Math.round((total * basis(l) / sum) * 100) / 100 : 0;
      const onHand = Math.min(Math.max(Number(l.on_hand), 0), Number(l.quantity));
      const toStock = Number(l.quantity) ? Math.round(share * onHand / Number(l.quantity) * 100) / 100 : 0;
      const newCost = Number(l.on_hand) > 0 ? (Number(l.avg_cost) * Number(l.on_hand) + toStock) / Number(l.on_hand) : Number(l.avg_cost);
      return { ...l, share, toStock, toSold: share - toStock, newCost };
    });
  }, [data, method, weights, total]);

  const post = () => run(async () => {
    try {
      const r = await inv('allocate_landed_cost', {
        p_receipt: receipt, p_method: method,
        p_charges: charges.filter((c) => picked.includes(keyOf(c))).map((c) => ({ bill_id: c.bill_id, line_no: c.line_no })),
        p_weights: Object.fromEntries(Object.entries(weights).filter(([, v]) => v !== '')),
        p_date: date, p_note: null
      });
      toast.success(`Landed cost ${r.number} posted`, { detail: `${money(r.to_stock)} into stock${Number(r.to_cost_of_sales) ? `, ${money(r.to_cost_of_sales)} to cost of sales` : ''}` });
      setPicked([]);
      setConfirming(false);
      await reload();
      onDone();
    } catch (err: any) {
      toast.error('Could not post the landed cost', { detail: err.message });
      setConfirming(false);
    }
  });

  if (error) return <ErrorNotice message={error} onRetry={reload} />;
  if (!data) return <SkeletonTable rows={3} columns={4} />;
  return (
    <>
      <section className="card">
        <h2 style={{ marginTop: 0 }}>1. Pick the charges</h2>
        <p className="muted small">Lines on posted bills that aren&apos;t stock items, from 120 days before this receipt on. Bills from {data.receipt.vendor || 'the supplier'} come first.</p>
        {charges.length === 0 ? <EmptyState compact icon="invoice" title="No charges left to spread" line="Enter the freight or customs bill in Accounting, Bills first." action={{ label: 'Open bills', href: '/dashboard/accounting/bills' }} /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th><span className="sr-only">Use</span></th><th>Bill</th><th className={styles.hideSm}>Supplier</th><th>Line</th><th className={styles.hideMd}>Account</th><th className="num">Amount</th></tr></thead>
              <tbody>
                {charges.map((c) => (
                  <tr key={keyOf(c)}>
                    <td><input type="checkbox" aria-label={`Use ${c.description || 'line'}`} style={{ width: 22, height: 22 }} checked={picked.includes(keyOf(c))}
                      onChange={() => setPicked((p) => p.includes(keyOf(c)) ? p.filter((x) => x !== keyOf(c)) : [...p, keyOf(c)])} /></td>
                    <td>{c.bill_number}<span className="muted small"> {formatDate(c.bill_date)}</span></td>
                    <td className={styles.hideSm}>{c.vendor}</td><td className="wrap">{c.description}</td><td className={styles.hideMd}>{c.account}</td><td className="num">{money(c.amount)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <section className="card">
        <h2 style={{ marginTop: 0 }}>2. Choose how to spread {money(total)}</h2>
        <Segmented label="Spread method" value={method} onChange={setMethod} options={METHODS.map((m) => ({ value: m.key, label: m.label }))} />
        <p className="muted small">{METHODS.find((m) => m.key === method)?.line} Units already sold carry their share to cost of sales; units on the shelf get a higher cost.</p>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Item</th><th className={`num ${styles.hideSm}`}>Received</th>{method === 'value' && <th className={`num ${styles.hideSm}`}>Value</th>}{method === 'weight' && <th className="num">kg each</th>}<th className="num">Share</th><th className={`num ${styles.hideMd}`}>Into stock</th><th className={`num ${styles.hideMd}`}>To cost of sales</th><th className={`num ${styles.hideSm}`}>Unit cost now</th><th className="num">After</th></tr></thead>
            <tbody>
              {preview.map((l: any) => (
                <tr key={l.item_id}>
                  <td className="wrap">{l.name}<span className="muted small"> {l.sku}</span></td>
                  <td className={`num ${styles.hideSm}`}>{l.quantity}</td>
                  {method === 'value' && <td className={`num ${styles.hideSm}`}>{money(l.value)}</td>}
                  {method === 'weight' && <td className="num"><input aria-label={`Weight of ${l.name}`} type="number" min="0" step="0.001" style={{ width: 90 }} value={weights[l.item_id] || ''} onChange={(e) => setWeights({ ...weights, [l.item_id]: e.target.value })} /></td>}
                  <td className="num">{money(l.share)}</td>
                  <td className={`num ${styles.hideMd}`}>{money(l.toStock)}</td>
                  <td className={`num ${styles.hideMd}`}>{money(l.toSold)}</td>
                  <td className={`num ${styles.hideSm}`}>{money(l.avg_cost)}</td>
                  <td className="num"><b>{money(l.newCost)}</b></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div className="form-actions" style={{ alignItems: 'end' }}>
          <label style={{ maxWidth: 180 }}>Posting date<input type="date" value={date} onChange={(e) => setDate(e.target.value)} /></label>
          {!confirming ? (
            <button type="button" className="primary" disabled={!canPost || busy || total <= 0} onClick={() => setConfirming(true)}>Post landed cost</button>
          ) : (
            <>
              <span className="small" role="status">This posts a journal entry moving {money(total)} out of the charge accounts. Sure?</span>
              <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={post}>{busy ? 'Posting…' : 'Yes, post it'}</button>
              <button type="button" onClick={() => setConfirming(false)}>Cancel</button>
            </>
          )}
        </div>
      </section>
      {data.history.length > 0 && <p className="muted small">Already spread on this receipt: {data.history.map((h: any) => `#${h.number} ${money(h.total)} (${h.method})`).join(', ')}</p>}
    </>
  );
}
