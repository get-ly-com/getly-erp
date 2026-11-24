import { FormEvent, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import { inv, useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function HsCodes() {
  return <AppShell><HsApp /></AppShell>;
}

function HsApp() {
  const { data, error, reload } = useRpc<any>('inventory', 'hs_overview');
  const [form, setForm] = useState<any>({ id: null, code: '', description: '', duty_rate: '' });
  const [filter, setFilter] = useState('');
  const [receipt, setReceipt] = useState('');
  const [show, setShow] = useState<'all' | 'unset'>('all');
  const { busy, run } = useSubmit();

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await inv('save_hs_code', { p_id: form.id, p_code: form.code, p_description: form.description, p_duty_rate: Number(form.duty_rate || 0) });
        toast.success(form.id ? 'HS code saved' : 'HS code added');
        setForm({ id: null, code: '', description: '', duty_rate: '' });
        reload();
      } catch (err: any) {
        toast.error('Could not save the HS code', { detail: err.message });
      }
    });
  };

  const assign = async (item: string, hs: string) => {
    try {
      await inv('set_item_hs_code', { p_item: item, p_hs: hs || null });
      toast.success(hs ? 'HS code set' : 'HS code cleared');
      reload();
    } catch (err: any) {
      toast.error('Could not set the HS code', { detail: err.message });
    }
  };

  const unset = (data?.items || []).filter((i: any) => !i.hs_code_id);
  const items = (data?.items || []).filter((i: any) => (show === 'all' || !i.hs_code_id) && (!filter || `${i.name} ${i.sku || ''}`.toLowerCase().includes(filter.toLowerCase())));
  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="HS customs codes" line="Give each item its customs tariff code and duty rate. When the customs bill comes in, spread it over the goods by the duty each line really carries." />
      <InventoryNav />
      <ErrorNotice title="Could not load HS codes" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${items.length} ${items.length === 1 ? 'item' : 'items'} shown` : 'Loading codes'}</p>
      {!data ? <SkeletonTable rows={4} columns={4} /> : (
        <>
          <Attention clear="Every item has an HS code, so duty spreads fairly." points={[
            data.codes.length === 0 && { label: 'No HS codes yet. Add the codes your customs broker uses.' },
            data.codes.length > 0 && unset.length > 0 && { label: `${unset.length} ${unset.length === 1 ? 'item has' : 'items have'} no HS code and carry no share of duty`, action: 'Show', onClick: () => setShow('unset') }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Items without a code" value={unset.length} tone={unset.length ? 'warn' : 'good'} note={`of ${(data.items || []).length} items`} />
            <Stat label="Codes" value={data.codes.length} />
            <Stat label="Receipts to spread duty on" value={data.receipts.length} />
          </div>
          <section className="card">
            <h2 style={{ marginTop: 0 }}>Your codes</h2>
            <form className="form-grid" onSubmit={save} style={{ alignItems: 'end' }}>
              <label>HS code<input required placeholder="8471.30" value={form.code} onChange={(e) => setForm({ ...form, code: e.target.value })} /></label>
              <label>What it covers<input required placeholder="Portable computers" value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} /></label>
              <label>Duty %<input type="number" min="0" max="500" step="0.001" value={form.duty_rate} onChange={(e) => setForm({ ...form, duty_rate: e.target.value })} /></label>
              <div className="form-actions"><button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : form.id ? 'Save code' : 'Add code'}</button>
                {form.id && <button type="button" onClick={() => setForm({ id: null, code: '', description: '', duty_rate: '' })}>Cancel</button>}</div>
            </form>
            {data.codes.length === 0 ? <EmptyState compact icon="inventory" title="No codes yet" line="Add the codes your customs broker uses, in the form above." /> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Code</th><th className={styles.hideSm}>Covers</th><th className="num">Duty</th><th className={`num ${styles.hideSm}`}>Items</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>{data.codes.map((c: any) => (
                    <tr key={c.id}><td>{c.code}</td><td className={`wrap ${styles.hideSm}`}>{c.description}</td><td className="num">{Number(c.duty_rate)}%</td><td className={`num ${styles.hideSm}`}>{c.items}</td>
                      <td><button type="button" className="small" aria-label={`Edit ${c.code}`} onClick={() => setForm({ id: c.id, code: c.code, description: c.description, duty_rate: c.duty_rate })}>Edit</button></td></tr>
                  ))}</tbody>
                </table>
              </div>
            )}
          </section>

          {data.codes.length > 0 && (
            <section className="card">
              <h2 style={{ marginTop: 0 }}>Items</h2>
              <div className={styles.toolbar} style={{ marginBottom: 'var(--s-3)' }}>
                <SearchBox value={filter} onChange={setFilter} label="Find an item" placeholder="Name or SKU" />
                <Segmented label="Show" value={show} onChange={setShow} options={[
                  { value: 'all', label: `All ${(data.items || []).length}` },
                  { value: 'unset', label: `Not set ${unset.length}` }
                ]} />
              </div>
              {items.length === 0 && <EmptyState compact icon="search" title="No items match" line="Try another name or filter." action={{ label: 'Clear filters', onClick: () => { setFilter(''); setShow('all'); } }} />}
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Item</th><th>HS code</th></tr></thead>
                  <tbody>{items.slice(0, 200).map((i: any) => (
                    <tr key={i.id}><td>{i.name}<span className="muted small"> {i.sku}</span></td>
                      <td><select aria-label={`HS code for ${i.name}`} value={i.hs_code_id || ''} onChange={(e) => assign(i.id, e.target.value)}>
                        <option value="">Not set</option>{data.codes.map((c: any) => <option key={c.id} value={c.id}>{c.code} · {c.description} ({Number(c.duty_rate)}%)</option>)}
                      </select></td></tr>
                  ))}</tbody>
                </table>
              </div>
            </section>
          )}

          <section className="card">
            <h2 style={{ marginTop: 0 }}>Spread a customs duty bill</h2>
            {data.receipts.length === 0 ? <EmptyState compact icon="inventory" title="Nothing received yet" line="Receive goods in Goods in first." action={{ label: 'Go to goods in', href: '/dashboard/inventory/receiving' }} /> : (
              <label>Receipt<select value={receipt} onChange={(e) => setReceipt(e.target.value)}>
                <option value="">Choose a receipt</option>
                {data.receipts.map((r: any) => <option key={r.id} value={r.id}>Receipt {r.number} · {formatDate(r.received_on)}{r.po_number ? ` · ${r.po_number}` : ''}</option>)}
              </select></label>
            )}
            {receipt && <Duty key={receipt} receipt={receipt} canPost={data.can_post} />}
          </section>
        </>
      )}
    </div>
  );
}

function Duty({ receipt, canPost }: { receipt: string; canPost: boolean }) {
  const { data, error, reload } = useRpc<any>('inventory', 'receipt_duty', { p_receipt: receipt });
  const sources = useRpc<any>('inventory', 'landed_cost_sources', { p_receipt: receipt });
  const [picked, setPicked] = useState<string[]>([]);
  const [date, setDate] = useState(today());
  const [confirming, setConfirming] = useState(false);
  const { busy, run } = useSubmit();
  const charges: any[] = sources.data?.charges || [];
  const key = (c: any) => `${c.bill_id}:${c.line_no}`;
  const total = charges.filter((c) => picked.includes(key(c))).reduce((s, c) => s + Number(c.amount), 0);

  const post = () => run(async () => {
    try {
      const r = await inv('allocate_duty', { p_receipt: receipt, p_date: date,
        p_charges: charges.filter((c) => picked.includes(key(c))).map((c) => ({ bill_id: c.bill_id, line_no: c.line_no })) });
      toast.success(`Duty spread as landed cost ${r.number}`, { detail: `${money(r.to_stock)} into stock${Number(r.to_cost_of_sales) ? `, ${money(r.to_cost_of_sales)} to cost of sales` : ''}` });
      setPicked([]); setConfirming(false);
      reload(); sources.reload();
    } catch (err: any) {
      toast.error('Could not spread the duty', { detail: err.message });
      setConfirming(false);
    }
  });

  if (error || sources.error) return <ErrorNotice message={error || sources.error} onRetry={() => { reload(); sources.reload(); }} />;
  if (!data || !sources.data) return <SkeletonTable rows={3} columns={4} />;
  const totalDuty = Number(data.total_duty);
  return (
    <div className="stack">
      {Number(data.missing) > 0 && <p className="small" role="note"><span className="badge warn">{data.missing} item{Number(data.missing) === 1 ? '' : 's'} without an HS code</span> They carry no share of the duty until you set one.</p>}
      <div className="table-wrap">
        <table>
          <thead><tr><th>Item</th><th className={`num ${styles.hideSm}`}>Received</th><th className={`num ${styles.hideSm}`}>Value</th><th className={styles.hideSm}>HS code</th><th className="num">Expected duty</th><th className="num">Share of the bill</th></tr></thead>
          <tbody>{data.lines.map((l: any) => (
            <tr key={l.item_id}><td className="wrap">{l.name}</td><td className={`num ${styles.hideSm}`}>{l.quantity}</td><td className={`num ${styles.hideSm}`}>{money(l.value)}</td>
              <td className={styles.hideSm}>{l.hs_code ? `${l.hs_code} (${Number(l.duty_rate)}%)` : <span className="muted">Not set</span>}</td>
              <td className="num">{money(l.duty)}</td>
              <td className="num">{totalDuty > 0 ? money(Math.round(total * Number(l.duty) / totalDuty * 100) / 100) : '–'}</td></tr>
          ))}</tbody>
          <tfoot><tr><th>Expected duty</th><th className={styles.hideSm} /><th className={styles.hideSm} /><th className={styles.hideSm} /><th className="num">{money(totalDuty)}</th><th className="num">{money(total)}</th></tr></tfoot>
        </table>
      </div>
      <h3 style={{ margin: 0 }}>Pick the customs bill line</h3>
      {charges.length === 0 ? <EmptyState compact icon="invoice" title="No unspread charges found" line="Enter the customs bill in Accounting, Bills first." action={{ label: 'Open bills', href: '/dashboard/accounting/bills' }} /> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th><span className="sr-only">Use</span></th><th>Bill</th><th className={styles.hideSm}>Supplier</th><th>Line</th><th className="num">Amount</th></tr></thead>
            <tbody>{charges.map((c) => (
              <tr key={key(c)}><td><input type="checkbox" style={{ width: 22, height: 22 }} aria-label={`Use ${c.description || 'line'}`} checked={picked.includes(key(c))}
                onChange={() => setPicked((p) => p.includes(key(c)) ? p.filter((x) => x !== key(c)) : [...p, key(c)])} /></td>
                <td>{c.bill_number}</td><td className={styles.hideSm}>{c.vendor}</td><td className="wrap">{c.description}</td><td className="num">{money(c.amount)}</td></tr>
            ))}</tbody>
          </table>
        </div>
      )}
      {total > 0 && totalDuty > 0 && Math.abs(total - totalDuty) > 0.01 && <p className="small muted">The bill is {money(total - totalDuty)} {total > totalDuty ? 'more' : 'less'} than the HS rates suggest. It is still spread in the same proportions.</p>}
      {!canPost && <p className="muted small">Only owners and admins can post this, because it changes the books.</p>}
      <div className="form-actions" style={{ alignItems: 'end' }}>
        <label style={{ maxWidth: 180 }}>Posting date<input type="date" value={date} onChange={(e) => setDate(e.target.value)} /></label>
        {!confirming ? <button type="button" className="primary" disabled={!canPost || busy || total <= 0 || totalDuty <= 0} onClick={() => setConfirming(true)}>Spread duty</button> : (
          <><span className="small" role="status">This posts a journal entry moving {money(total)} into stock and cost of sales. Sure?</span>
            <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={post}>{busy ? 'Posting…' : 'Yes, post it'}</button><button type="button" onClick={() => setConfirming(false)}>Cancel</button></>
        )}
      </div>
    </div>
  );
}
