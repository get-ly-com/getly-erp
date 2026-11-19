import Link from 'next/link';
import { FormEvent, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import Modal from '@/components/Modal';
import { inv, useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function ClientStock() {
  return <AppShell><ClientStockApp /></AppShell>;
}

const lastMonth = () => {
  const d = new Date();
  d.setDate(1);
  d.setMonth(d.getMonth() - 1);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
};

function ClientStockApp() {
  const [month, setMonth] = useState(lastMonth());
  const { data, error, reload } = useRpc<any>('inventory', 'client_stock_overview', { p_month: `${month}-01` });
  const [moving, setMoving] = useState<'in' | 'out' | null>(null);
  const [rate, setRate] = useState<any>(null);
  const [confirming, setConfirming] = useState(false);
  const { busy, run } = useSubmit();

  const bill = () => run(async () => {
    try {
      const r = await inv('run_storage_billing', { p_month: `${month}-01` });
      toast.success(r.invoices ? `${r.invoices} storage invoice${r.invoices === 1 ? '' : 's'} drafted` : 'Nothing new to bill',
        { detail: `${money(r.total)} in drafts${r.already_billed ? `, ${r.already_billed} already billed for this month` : ''}. Review and send them in Accounting, Invoices.` });
      setConfirming(false);
      reload();
    } catch (err: any) {
      toast.error('The billing run didn’t finish', { detail: err.message });
      setConfirming(false);
    }
  });

  const toBill = (data?.billing || []).filter((b: any) => !b.invoice_id && Number(b.amount) > 0);
  const toBillTotal = toBill.reduce((s: number, b: any) => s + Number(b.amount), 0);
  const noRate = (data?.billing || []).filter((b: any) => b.per_pallet_day == null && b.per_bin_day == null);
  const [search, setSearch] = useState('');
  const q = search.trim().toLowerCase();
  const balances = (data?.balances || []).filter((b: any) => !q || `${b.customer} ${b.sku} ${b.description || ''}`.toLowerCase().includes(q));
  const clients = new Set((data?.balances || []).map((b: any) => b.customer_id)).size;
  const pallets = (data?.balances || []).reduce((n: number, b: any) => n + Number(b.pallets || 0), 0);
  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Client-owned stock" line="Goods you store for clients. They stay on the client's books, never in your stock value, and you bill them for the space they use.">
        <button type="button" className="primary" onClick={() => setMoving('in')}>Book goods in</button>
        <button type="button" onClick={() => setMoving('out')}>Book goods out</button>
      </PageHead>
      <InventoryNav />
      <ErrorNotice title="Could not load client stock" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${balances.length} stock lines shown` : 'Loading client stock'}</p>
      {!data ? <SkeletonTable rows={4} columns={5} /> : (
        <>
          <Attention clear={`Storage for ${month} is billed and every client has a rate.`} points={[
            toBill.length > 0 && { label: `${money(toBillTotal)} of storage for ${month} is not billed yet (${toBill.length} ${toBill.length === 1 ? 'client' : 'clients'})`, action: data.can_bill ? 'Run billing' : undefined, onClick: data.can_bill ? () => setConfirming(true) : undefined },
            noRate.length > 0 && { label: `${noRate.length} ${noRate.length === 1 ? 'client has' : 'clients have'} no storage rate, so nothing is billed for them` }
          ]} />
          <div className={styles.statRow}>
            <Stat label={`To bill for ${month}`} value={money(toBillTotal)} tone={toBill.length ? 'warn' : 'good'} note={`${toBill.length} ${toBill.length === 1 ? 'client' : 'clients'}`} />
            <Stat label="Clients storing goods" value={clients} />
            <Stat label="Pallets on hand" value={pallets} />
          </div>
          <section className="card">
            <h2 style={{ marginTop: 0 }}>On hand for clients</h2>
            <p className="muted small">None of this is in Stock value or your balance sheet.</p>
            {data.balances.length > 0 && <div style={{ marginBottom: 'var(--s-3)' }}><SearchBox value={search} onChange={setSearch} label="Search client stock" placeholder="Client or item" /></div>}
            {data.balances.length === 0 ? <EmptyState compact icon="inventory" title="Nothing stored for clients" line="Book goods in when a client's delivery arrives." action={{ label: 'Book goods in', onClick: () => setMoving('in') }} />
              : balances.length === 0 ? <EmptyState compact icon="search" title="No stock matches" line="Try another client or item." action={{ label: 'Clear filters', onClick: () => setSearch('') }} /> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Client</th><th>Item</th><th className="num">Quantity</th><th className={`num ${styles.hideSm}`}>Pallets</th><th className={`num ${styles.hideSm}`}>Bins</th></tr></thead>
                <tbody>{balances.map((b: any) => (
                  <tr key={b.customer_id + b.sku}><td>{b.customer}</td><td>{b.sku}<span className="muted small"> {b.description}</span></td>
                    <td className="num">{Number(b.quantity)}</td><td className={`num ${styles.hideSm}`}>{Number(b.pallets)}</td><td className={`num ${styles.hideSm}`}>{Number(b.bins)}</td></tr>
                ))}</tbody>
              </table></div>
            )}
          </section>

          <section className="card">
            <div style={{ display: 'flex', gap: 12, alignItems: 'end', flexWrap: 'wrap' }}>
              <h2 style={{ margin: 0, flex: 1 }}>Storage billing</h2>
              <label style={{ maxWidth: 200, width: '100%' }}>Month<input type="month" value={month} onChange={(e) => setMonth(e.target.value)} /></label>
            </div>
            <p className="muted small">Each day&apos;s closing pallets and bins per client, added up over the month, times the client&apos;s rate.</p>
            {data.billing.length === 0 ? <EmptyState compact icon="invoice" title="No clients with stored goods or rates yet" line="Book goods in for a client, then set their rate." /> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Client</th><th className={`num ${styles.hideMd}`}>Per pallet-day</th><th className={`num ${styles.hideMd}`}>Per bin-day</th><th className={`num ${styles.hideSm}`}>Pallet-days</th><th className={`num ${styles.hideSm}`}>Bin-days</th><th className="num">Amount</th><th>Invoice</th><th><span className="sr-only">Rates</span></th></tr></thead>
                <tbody>{data.billing.map((b: any) => (
                  <tr key={b.customer_id}><td>{b.customer}</td>
                    <td className={`num ${styles.hideMd}`}>{b.per_pallet_day == null ? <span className="muted">Not set</span> : money(b.per_pallet_day)}</td>
                    <td className={`num ${styles.hideMd}`}>{b.per_bin_day == null ? <span className="muted">Not set</span> : money(b.per_bin_day)}</td>
                    <td className={`num ${styles.hideSm}`}>{Number(b.pallet_days)}</td><td className={`num ${styles.hideSm}`}>{Number(b.bin_days)}</td><td className="num">{money(b.amount)}</td>
                    <td>{b.invoice_id ? <Link href={`/saas/accounting/invoices?open=${b.invoice_id}`}>Billed {money(b.billed)}</Link> : <span className="muted">Not yet</span>}</td>
                    <td>{data.can_bill && <button type="button" className="small" aria-label={`Rates for ${b.customer}`} onClick={() => setRate(b)}>Rates</button>}</td></tr>
                ))}</tbody>
              </table></div>
            )}
            {data.can_bill ? (
              <div className="form-actions">
                {!confirming ? <button type="button" disabled={busy || toBill.length === 0} onClick={() => setConfirming(true)}>Run billing for {month}</button> : (
                  <><span className="small" role="status">This drafts {toBill.length} invoice{toBill.length === 1 ? '' : 's'} for {money(toBill.reduce((s: number, b: any) => s + Number(b.amount), 0))}. Clients already billed for this month are skipped.</span>
                    <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={bill}>{busy ? 'Drafting…' : 'Yes, draft them'}</button><button type="button" onClick={() => setConfirming(false)}>Cancel</button></>
                )}
              </div>
            ) : <p className="muted small">Only owners and admins can set rates and run billing.</p>}
          </section>

          {data.moves.length > 0 && (
            <section className="card">
              <h2 style={{ marginTop: 0 }}>Recent movements</h2>
              <div className="table-wrap"><table>
                <thead><tr><th>Date</th><th>Client</th><th className={styles.hideSm}>Item</th><th className="num">Quantity</th><th className={`num ${styles.hideSm}`}>Pallets</th><th className={`num ${styles.hideSm}`}>Bins</th><th className={styles.hideMd}>Reference</th></tr></thead>
                <tbody>{data.moves.map((m: any) => (
                  <tr key={m.id}><td>{formatDate(m.moved_on)}</td><td>{m.customer}</td><td className={styles.hideSm}>{m.sku}</td><td className="num">{Number(m.quantity) > 0 ? '+' : ''}{Number(m.quantity)}</td>
                    <td className={`num ${styles.hideSm}`}>{Number(m.pallets)}</td><td className={`num ${styles.hideSm}`}>{Number(m.bins)}</td><td className={styles.hideMd}>{m.reference}{m.location && <span className="muted small"> {m.location}</span>}</td></tr>
                ))}</tbody>
              </table></div>
            </section>
          )}
        </>
      )}
      {moving && data && <MoveModal direction={moving} data={data} onClose={() => setMoving(null)} onSaved={() => { setMoving(null); reload(); }} />}
      {rate && <RateModal row={rate} onClose={() => setRate(null)} onSaved={() => { setRate(null); reload(); }} />}
    </div>
  );
}

function MoveModal({ direction, data, onClose, onSaved }: { direction: 'in' | 'out'; data: any; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState<any>({ customer: '', sku: '', description: '', quantity: '', pallets: '', bins: '', location: '', reference: '', date: today() });
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });
  const sign = direction === 'in' ? 1 : -1;
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await inv('client_stock_move', { p_customer: f.customer, p_sku: f.sku, p_description: f.description, p_quantity: sign * Number(f.quantity),
          p_pallets: sign * Number(f.pallets || 0), p_bins: sign * Number(f.bins || 0), p_location: f.location || null, p_reference: f.reference, p_date: f.date });
        toast.success(direction === 'in' ? 'Goods booked in' : 'Goods booked out');
        onSaved();
      } catch (err: any) {
        toast.error('That didn’t save', { detail: err.message });
      }
    });
  };
  return (
    <Modal title={direction === 'in' ? 'Book client goods in' : 'Book client goods out'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          <label>Client<select required value={f.customer} onChange={set('customer')}><option value="">Choose</option>{data.customers.map((c: any) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
          <label>Client&apos;s item code<input required list="client-skus" value={f.sku} onChange={set('sku')} /></label>
          <datalist id="client-skus">{data.balances.filter((b: any) => b.customer_id === f.customer).map((b: any) => <option key={b.sku} value={b.sku}>{b.description}</option>)}</datalist>
          {direction === 'in' && <label>Description<input value={f.description} onChange={set('description')} /></label>}
          <label>Quantity<input required type="number" min="0.001" step="0.001" value={f.quantity} onChange={set('quantity')} /></label>
          <label>Pallets {direction === 'in' ? 'used' : 'freed'}<input type="number" min="0" step="0.5" value={f.pallets} onChange={set('pallets')} /></label>
          <label>Bins {direction === 'in' ? 'used' : 'freed'}<input type="number" min="0" step="1" value={f.bins} onChange={set('bins')} /></label>
          <label>Warehouse<select value={f.location} onChange={set('location')}><option value="">Any</option>{data.locations.map((l: any) => <option key={l.id} value={l.id}>{l.name}</option>)}</select></label>
          <label>Reference<input placeholder={direction === 'in' ? 'GRN or truck number' : 'Delivery order'} value={f.reference} onChange={set('reference')} /></label>
          <label>Date<input type="date" max={today()} value={f.date} onChange={set('date')} /></label>
        </div>
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function RateModal({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => void }) {
  const [pallet, setPallet] = useState(row.per_pallet_day ?? '');
  const [bin, setBin] = useState(row.per_bin_day ?? '');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await inv('save_storage_rate', { p_customer: row.customer_id, p_per_pallet_day: Number(pallet || 0), p_per_bin_day: Number(bin || 0) });
        toast.success('Rates saved');
        onSaved();
      } catch (err: any) {
        toast.error('Could not save the rates', { detail: err.message });
      }
    });
  };
  return (
    <Modal title={`Storage rates for ${row.customer}`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          <label>Per pallet per day<input type="number" min="0" step="0.0001" value={pallet} onChange={(e) => setPallet(e.target.value)} /></label>
          <label>Per bin per day<input type="number" min="0" step="0.0001" value={bin} onChange={(e) => setBin(e.target.value)} /></label>
        </div>
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
