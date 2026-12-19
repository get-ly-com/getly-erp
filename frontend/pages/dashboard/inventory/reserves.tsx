import { FormEvent, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import OrderStockPanel from '@/components/OrderStockPanel';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import { inv, useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

const REASONS: Record<string, string> = { customer: 'For a customer', project: 'For a project', safety: 'Safety buffer', quality_hold: 'Quality hold', other: 'Other' };
const BLANK = { id: null as string | null, item: '', qty: '', reason: 'customer', reserved_for: '', until: '' };

export default function StockReserves() {
  return <AppShell><ReservesApp /></AppShell>;
}

function ReservesApp() {
  const { data, error, reload } = useRpc<any>('inventory', 'reserves_overview');
  const account = useAccount();
  const [form, setForm] = useState(BLANK);
  const [filter, setFilter] = useState('');
  const [show, setShow] = useState<'reserved' | 'all'>('reserved');
  const { busy, run } = useSubmit();

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await inv('reserve_save', { p_id: form.id, p_item: form.item, p_qty: Number(form.qty), p_reason: form.reason,
          p_reserved_for: form.reserved_for, p_until: form.until || null });
        toast.success(form.id ? 'Reserve saved' : 'Stock reserved');
        setForm(BLANK);
        reload();
      } catch (err: any) {
        toast.error('Could not save the reserve', { detail: err.message });
      }
    });
  };

  const release = async (id: string) => {
    try {
      await inv('reserve_release', { p_id: id });
      toast.success('Reserve released, the stock is free again');
      reload();
    } catch (err: any) {
      toast.error('Could not release the reserve', { detail: err.message });
    }
  };

  const reserves: any[] = data?.reserves || [];
  const items: any[] = data?.items || [];
  const short = items.filter((i) => Number(i.short) > 0);
  const expired = reserves.filter((r) => r.expired);
  const shownItems = items.filter((i) => (show === 'all' || Number(i.reserved) > 0) && (!filter || `${i.name} ${i.sku || ''}`.toLowerCase().includes(filter.toLowerCase())));

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Stock reserves" line="Put stock aside for a customer, a project, a safety buffer or a quality hold, and see how much of each item is still free to sell." />
      <InventoryNav />
      <ErrorNotice title="Could not load stock reserves" message={error} onRetry={reload} />
      <OrderStockPanel canManage={Boolean(account?.isManager)} onChanged={reload} />
      {!data ? <SkeletonTable rows={4} columns={5} /> : (
        <>
          <div className={styles.statRow}>
            <Stat label="Active reserves" value={reserves.length} />
            <Stat label="Value held" value={money(reserves.reduce((s, r) => s + Number(r.value || 0), 0))} />
            <Stat label="Items over reserved" value={short.length} tone={short.length ? 'warn' : 'good'} />
            <Stat label="Past their end date" value={expired.length} tone={expired.length ? 'warn' : 'good'} />
          </div>

          <section className="card">
            <h2 style={{ marginTop: 0 }}>{form.id ? 'Change a reserve' : 'Reserve stock'}</h2>
            <form className="form-grid" onSubmit={save} style={{ alignItems: 'end' }}>
              <label>Item<select required value={form.item} onChange={(e) => setForm({ ...form, item: e.target.value })}>
                <option value="">Choose an item</option>
                {items.map((i) => <option key={i.id} value={i.id}>{i.name} ({Number(i.free)} free)</option>)}
              </select></label>
              <label>Quantity<input required type="number" min="0.001" step="any" value={form.qty} onChange={(e) => setForm({ ...form, qty: e.target.value })} /></label>
              <label>Reason<select value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })}>
                {Object.entries(REASONS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
              </select></label>
              <label>Held for<input placeholder="Customer or project name" value={form.reserved_for} onChange={(e) => setForm({ ...form, reserved_for: e.target.value })} /></label>
              <label>Hold until<input type="date" value={form.until} onChange={(e) => setForm({ ...form, until: e.target.value })} /></label>
              <div className="form-actions"><button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : form.id ? 'Save reserve' : 'Reserve'}</button>
                {form.id && <button type="button" onClick={() => setForm(BLANK)}>Cancel</button>}</div>
            </form>
          </section>

          <section className="card">
            <h2 style={{ marginTop: 0 }}>Active reserves</h2>
            {reserves.length === 0 ? <EmptyState compact icon="inventory" title="Nothing reserved" line="All stock is free to sell. Reserve stock in the form above." /> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Item</th><th className="num">Quantity</th><th>Reason</th><th className={styles.hideSm}>Held for</th><th>Until</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>{reserves.map((r) => (
                    <tr key={r.id}>
                      <td>{r.item}<span className="muted small"> {r.sku}</span></td>
                      <td className="num">{Number(r.qty)}</td>
                      <td>{REASONS[r.reason] || r.reason}</td>
                      <td className={styles.hideSm}>{r.reserved_for || '—'}</td>
                      <td>{r.until_date ? formatDate(r.until_date) : 'No end date'}{r.expired && <span className="muted small"> · past, release or extend</span>}</td>
                      <td>
                        <button type="button" className="small" aria-label={`Edit reserve for ${r.item}`} onClick={() => setForm({ id: r.id, item: r.item_id, qty: String(r.qty), reason: r.reason, reserved_for: r.reserved_for || '', until: r.until_date || '' })}>Edit</button>{' '}
                        <button type="button" className="small" aria-label={`Release reserve for ${r.item}`} onClick={() => release(r.id)}>Release</button>
                      </td>
                    </tr>
                  ))}</tbody>
                </table>
              </div>
            )}
          </section>

          <section className="card">
            <h2 style={{ marginTop: 0 }}>Free stock by item</h2>
            <div className={styles.toolbar} style={{ marginBottom: 'var(--s-3)' }}>
              <SearchBox value={filter} onChange={setFilter} label="Find an item" placeholder="Name or SKU" />
              <Segmented label="Show" value={show} onChange={setShow} options={[
                { value: 'reserved', label: 'With reserves' },
                { value: 'all', label: `All ${items.length}` }
              ]} />
            </div>
            {shownItems.length === 0 ? <EmptyState compact icon="search" title="No items to show" line="Try another search or show all items." /> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Item</th><th className="num">On hand</th><th className="num">Reserved</th><th className="num">Free</th><th className={styles.hideSm}>Why</th></tr></thead>
                  <tbody>{shownItems.slice(0, 300).map((i) => (
                    <tr key={i.id}>
                      <td>{i.name}<span className="muted small"> {i.sku}</span></td>
                      <td className="num">{Number(i.on_hand)}</td>
                      <td className="num">{Number(i.reserved)}</td>
                      <td className="num">{Number(i.free)}{Number(i.short) > 0 && <span className="muted small"> ({Number(i.short)} short)</span>}</td>
                      <td className={`wrap ${styles.hideSm}`}>{i.why}</td>
                    </tr>
                  ))}</tbody>
                </table>
              </div>
            )}
          </section>
        </>
      )}
    </div>
  );
}
