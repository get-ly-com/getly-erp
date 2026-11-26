import Link from 'next/link';
import { useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate } from '@/lib/api';

export default function ClientAssets() {
  return <AppShell><AssetsApp /></AppShell>;
}

function AssetsApp() {
  const { data, error, reload } = useRpc<any[]>('inventory', 'client_assets', { p_customer: null });
  const [q, setQ] = useState('');
  const [show, setShow] = useState<'all' | 'ending' | 'covered'>('all');
  const soon = new Date(Date.now() + 60 * 86400000).toISOString().slice(0, 10);
  const ending = (u: any) => u.under_warranty && u.warranty_end && u.warranty_end <= soon;
  const keep = (u: any) => show === 'all' || (show === 'ending' ? ending(u) : u.under_warranty);
  const rows = (data || []).map((c) => ({ ...c, units: (c.units || []).filter(keep) }))
    .filter((c) => c.units.length > 0 && (!q || `${c.customer} ${c.units.map((u: any) => `${u.serial} ${u.item}`).join(' ')}`.toLowerCase().includes(q.toLowerCase())));
  const endingCount = (data || []).reduce((n, c) => n + (c.units || []).filter(ending).length, 0);
  const units = (data || []).reduce((n, c) => n + (c.units?.length || 0), 0);
  const covered = (data || []).reduce((n, c) => n + Number(c.under_warranty || 0), 0);

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Client asset register" line="Every serial-numbered unit each customer owns, with its warranty. Handy for repairs, recalls and renewals." />
      <InventoryNav />
      <ErrorNotice title="Could not load the asset register" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${rows.length} ${rows.length === 1 ? 'customer' : 'customers'} shown` : 'Loading'}</p>
      {!data ? <SkeletonTable rows={4} columns={4} /> : data.length === 0 ? (
        <EmptyState icon="inventory" title="No units sold by serial yet" line="Sell serial-tracked items and they show up here under each customer." action={{ label: 'Go to serial numbers', href: '/dashboard/inventory/serials' }} />
      ) : (
        <>
          <Attention clear="No warranty ends in the next 60 days." points={[
            endingCount > 0 && { label: `${endingCount} ${endingCount === 1 ? 'warranty ends' : 'warranties end'} in the next 60 days. A good time to offer a renewal.`, action: 'Show', onClick: () => setShow('ending') }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Units out there" value={units} note={`With ${data.length} ${data.length === 1 ? 'customer' : 'customers'}`} />
            <Stat label="Under warranty" value={covered} tone="good" />
            <Stat label="Ending in 60 days" value={endingCount} tone={endingCount ? 'warn' : undefined} />
          </div>
          <div className={styles.toolbar}>
            <SearchBox value={q} onChange={setQ} label="Search" placeholder="Customer, serial or item" />
            <Segmented label="Warranty" value={show} onChange={setShow} options={[
              { value: 'all', label: `All ${units}` },
              { value: 'covered', label: `Under warranty ${covered}` },
              { value: 'ending', label: `Ending soon ${endingCount}` }
            ]} />
          </div>
          {rows.length === 0 && <div className="card"><EmptyState compact icon="search" title="No units match" line="Try another customer, serial or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setShow('all'); } }} /></div>}
          {rows.map((c) => (
            <section key={c.customer_id} className="card">
              <h2 style={{ marginTop: 0 }}>{c.customer} <span className="muted small">{c.units.length} {c.units.length === 1 ? 'unit' : 'units'}, {c.under_warranty} under warranty</span></h2>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Serial</th><th className={styles.hideSm}>Item</th><th className={styles.hideMd}>Sold</th><th>Warranty</th><th className={styles.hideSm}>Invoice</th></tr></thead>
                  <tbody>
                    {c.units.map((u: any) => (
                      <tr key={u.id}>
                        <td><b>{u.serial}</b></td>
                        <td className={`wrap ${styles.hideSm}`}>{u.item}</td>
                        <td className={styles.hideMd}>{formatDate(u.sold_on)}</td>
                        <td>{u.warranty_end ? <span className={`badge ${u.under_warranty ? 'paid' : 'draft'}`}>{u.under_warranty ? 'Until' : 'Ended'} {formatDate(u.warranty_end)}</span> : <span className="muted">None</span>}</td>
                        <td className={styles.hideSm}>{u.invoice_id ? <Link href={`/dashboard/accounting/invoice/${u.invoice_id}`}>{u.invoice_number}</Link> : null}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          ))}
        </>
      )}
    </div>
  );
}
