import Link from 'next/link';
import { useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import InventoryNav from '@/components/InventoryNav';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate } from '@/lib/api';

export default function ClientAssets() {
  return <AppShell><AssetsApp /></AppShell>;
}

function AssetsApp() {
  const { data, error } = useRpc<any[]>('inventory', 'client_assets', { p_customer: null });
  const [q, setQ] = useState('');
  const rows = (data || []).filter((c) => !q || `${c.customer} ${(c.units || []).map((u: any) => `${u.serial} ${u.item}`).join(' ')}`.toLowerCase().includes(q.toLowerCase()));
  const units = (data || []).reduce((n, c) => n + (c.units?.length || 0), 0);
  const covered = (data || []).reduce((n, c) => n + Number(c.under_warranty || 0), 0);

  return (
    <div className="stack">
      <PageHead title="Client asset register" line="Every serial-numbered unit each customer owns, with its warranty. Handy for repairs, recalls and renewals." />
      <InventoryNav />
      {error && <p className="error">{error}</p>}
      {!data ? <SkeletonTable rows={4} columns={4} /> : data.length === 0 ? (
        <EmptyState icon="inventory" title="No units sold by serial yet" line="Sell serial-tracked items and they show up here under each customer." action={{ label: 'Go to serial numbers', href: '/saas/inventory/serials' }} />
      ) : (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Customers</div><div className="stat-value">{data.length}</div></div>
            <div className="card"><div className="stat-label">Units out there</div><div className="stat-value">{units}</div></div>
            <div className="card"><div className="stat-label">Under warranty</div><div className="stat-value">{covered}</div></div>
          </div>
          <input aria-label="Search" placeholder="Search by customer, serial or item" value={q} onChange={(e) => setQ(e.target.value)} />
          {rows.map((c) => (
            <section key={c.customer_id} className="card">
              <h2 style={{ marginTop: 0 }}>{c.customer} <span className="muted small">{c.units.length} {c.units.length === 1 ? 'unit' : 'units'}, {c.under_warranty} under warranty</span></h2>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Serial</th><th>Item</th><th>Sold</th><th>Warranty</th><th>Invoice</th></tr></thead>
                  <tbody>
                    {c.units.map((u: any) => (
                      <tr key={u.id}>
                        <td><b>{u.serial}</b></td>
                        <td className="wrap">{u.item}</td>
                        <td>{formatDate(u.sold_on)}</td>
                        <td>{u.warranty_end ? <span className={`badge ${u.under_warranty ? 'paid' : 'draft'}`}>{u.under_warranty ? 'Until' : 'Ended'} {formatDate(u.warranty_end)}</span> : <span className="muted">None</span>}</td>
                        <td>{u.invoice_id ? <Link href={`/saas/accounting/invoice/${u.invoice_id}`}>{u.invoice_number}</Link> : null}</td>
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
