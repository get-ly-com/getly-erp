import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { Attention } from '@/components/InventoryNav';
import { call, ops, qty } from '@/components/OpsKit';
import styles from '@/styles/inventory.module.css';
import { SkeletonPage } from '@/components/Skeleton';
import { formatDate, queryId } from '@/lib/api';

// A packing slip to print and put in the box: what's inside, carton by carton, without prices
export default function PackingSlip() {
  return <AppShell><SlipApp /></AppShell>;
}

function SlipApp() {
  const router = useRouter();
  const id = queryId(router.query.id as string | undefined);
  const [list, setList] = useState<any>(null);
  const [error, setError] = useState('');

  const load = () => {
    if (!id) return;
    setError('');
    call('pick_list', { p_id: id }).then(setList).catch((err) => setError(err.message));
  };
  useEffect(load, [id]);

  if (!list) return error ? <ErrorNotice title="Could not load the packing slip" message={error} onRetry={load} /> : <SkeletonPage />;
  const byId = Object.fromEntries(list.lines.map((line: any) => [line.id, line]));
  const weight = list.cartons.reduce((sum: number, c: any) => sum + Number(c.weight_kg), 0);

  return (
    <div className={`stack ${styles.screen}`}>
      <h1 className="sr-only">Packing slip for {list.source_ref}</h1>
      <div className={`${ops.spread} no-print`}>
        <Link className="button ghost" href={`/dashboard/inventory/shipping/${list.id}`}>Back to {list.number}</Link>
        <button type="button" className="primary always" onClick={() => window.print()}>Print or save as PDF</button>
      </div>
      <div className="no-print">
        <Attention title="Check before you print" points={[
          !list.ship_to && { label: 'No delivery address, so the slip shows only the customer name', action: 'Add one', href: `/dashboard/inventory/shipping/${list.id}` },
          list.cartons.length === 0 && { label: 'Not packed yet, so cartons and weight are missing', action: 'Pack it', href: `/dashboard/inventory/shipping/${list.id}` }
        ]} />
      </div>
      <article className={ops.sheet}>
        <header className={ops.sheetHead}>
          <div>
            <h2>Packing slip</h2>
            <div className="muted">{list.company}</div>
          </div>
          <dl style={{ margin: 0, display: 'grid', gridTemplateColumns: 'auto auto', gap: '2px 16px' }}>
            <dt className="muted">Order</dt><dd style={{ margin: 0 }}>{list.source_ref}</dd>
            <dt className="muted">Order date</dt><dd style={{ margin: 0 }}>{formatDate(list.invoice_date)}</dd>
            <dt className="muted">Pick list</dt><dd style={{ margin: 0 }}>{list.number}</dd>
            {list.shipped_on && <><dt className="muted">Shipped</dt><dd style={{ margin: 0 }}>{formatDate(list.shipped_on)}</dd></>}
            {list.carrier && <><dt className="muted">Carrier</dt><dd style={{ margin: 0 }}>{list.carrier}{list.service ? ` ${list.service}` : ''}</dd></>}
            {list.tracking_number && <><dt className="muted">Tracking</dt><dd style={{ margin: 0 }}>{list.tracking_number}</dd></>}
          </dl>
        </header>
        <section>
          <div className="muted small">Deliver to</div>
          <div className={ops.address}>{list.ship_to || list.customer}</div>
        </section>
        <table>
          <thead><tr><th>Item</th><th className={styles.hideSm}>SKU</th><th className="num">Quantity</th><th>Checked</th></tr></thead>
          <tbody>
            {list.lines.map((line: any) => (
              <tr key={line.id}>
                <td>{line.description}</td>
                <td className={styles.hideSm}>{line.sku}</td>
                <td className="num">{qty(line.picked || line.quantity)} {line.unit}</td>
                <td><span className={ops.tick} aria-hidden /></td>
              </tr>
            ))}
          </tbody>
        </table>
        {list.cartons.length > 0 && (
          <section>
            <div className="muted small">{list.cartons.length} {list.cartons.length === 1 ? 'carton' : 'cartons'}, {qty(weight)} kg in all</div>
            <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>
              {list.cartons.map((c: any) => (
                <li key={c.id}>Carton {c.number}: {c.contents.map((x: any) => `${x.quantity} × ${byId[x.line_id]?.description || 'item'}`).join(', ')} ({qty(c.weight_kg)} kg)</li>
              ))}
            </ul>
          </section>
        )}
        {list.notes && <p className="small">{list.notes}</p>}
        <footer className="muted small">Something missing or damaged? Contact {list.company} and quote {list.source_ref}.</footer>
      </article>
    </div>
  );
}
