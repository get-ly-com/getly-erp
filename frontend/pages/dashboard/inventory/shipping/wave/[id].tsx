import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import InventoryNav, { Attention } from '@/components/InventoryNav';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import { PickPill, call, ops, qty } from '@/components/OpsKit';
import { SkeletonPage } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, queryId } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// One walk through the shelves for several orders: each stop says how many to take and which order they're for
export default function WavePage() {
  return <AppShell><WaveApp /></AppShell>;
}

function WaveApp() {
  const router = useRouter();
  const id = queryId(router.query.id as string | undefined);
  const [wave, setWave] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    if (!id) return;
    try {
      setWave(await call('wave_sheet', { p_wave: id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => {
    load();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [id]);

  if (!wave) return <div className={`stack ${styles.screen}`}><InventoryNav />{error ? <ErrorNotice message={error} onRetry={() => load()} /> : <SkeletonPage />}</div>;
  const left = wave.lists.filter((l: any) => l.status === 'open').length;

  const confirm = () => run(async () => {
    try {
      const n = await call<number>('confirm_wave', { p_wave: wave.id });
      await load();
      toast.success(`${n} ${n === 1 ? 'order' : 'orders'} picked`, { detail: 'Sort them at the packing bench, then pack each one' });
    } catch (err: any) {
      toast.error('Could not confirm', { detail: err.message });
    }
  });

  const stops = wave.stops.length;
  const units = wave.stops.reduce((n: number, s: any) => n + Number(s.quantity || 0), 0);
  const noBin = wave.stops.filter((s: any) => !s.bin).length;

  return (
    <div className={`stack ${styles.screen}`}>
      <div className="page-head no-print">
        <div>
          <h1>Wave {wave.number}</h1>
          <p className="muted">{wave.note ? `${wave.note} · ` : ''}{wave.lists.length} orders · started {formatDate(wave.created_at)}</p>
        </div>
        <div className="row-actions">
          <button type="button" className="always" onClick={() => window.print()}>Print pick sheet</button>
          {wave.status === 'open' && left > 0 && <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={confirm}>{busy ? 'Confirming…' : 'Everything picked as listed'}</button>}
        </div>
      </div>
      <InventoryNav />
      <div className="no-print stack">
        <ErrorNotice message={wave && error ? error : ''} onRetry={() => load()} />
        <Attention clear="Every order in this wave is picked. Pack each one next." points={[
          left > 0 && { label: `${left} of ${wave.lists.length} ${wave.lists.length === 1 ? 'order' : 'orders'} still to pick` },
          noBin > 0 && { label: `${noBin} ${noBin === 1 ? 'stop has' : 'stops have'} no bin, so the walk is slower`, action: 'Set bins', href: '/dashboard/inventory/bins' }
        ]} />
        <div className={styles.statRow}>
          <Stat label="Orders still to pick" value={left} tone={left ? 'warn' : 'good'} note={`of ${wave.lists.length}`} />
          <Stat label="Stops on the walk" value={stops} note={`${qty(units)} units in all`} />
        </div>
      </div>

      <article className={ops.sheet}>
        <header className={ops.sheetHead}>
          <h2>Pick sheet, wave {wave.number}</h2>
          <span className="muted small">Walk in this order. Drop each order's share into its own tote.</span>
        </header>
        <table>
          <thead><tr><th>Where</th><th>Item</th><th className="num">Take</th><th>For</th><th className={styles.hideSm}>Done</th></tr></thead>
          <tbody>
            {wave.stops.map((stop: any, index: number) => (
              <tr key={index}>
                <td>{stop.bin ? <span className={ops.bin}>{stop.bin}</span> : <span className={`${ops.bin} ${ops.none}`}>No bin</span>}<span className={ops.sub}>{stop.place}</span></td>
                <td className="wrap"><span className={ops.title}>{stop.name}</span><span className={ops.sub}>{stop.sku}</span></td>
                <td className="num"><strong>{qty(stop.quantity)}</strong> <span className="muted">{stop.unit}</span></td>
                <td className="wrap small">{stop.picks.map((p: any) => `${p.quantity} for ${p.source_ref}`).join(', ')}</td>
                <td className={styles.hideSm}><span className={ops.tick} aria-hidden /></td>
              </tr>
            ))}
          </tbody>
        </table>
      </article>

      <section className="card no-print">
        <h2 style={{ marginTop: 0 }}>Orders in this wave</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>List</th><th className={styles.hideSm}>Order</th><th className={styles.hideSm}>Customer</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {wave.lists.map((l: any) => (
                <tr key={l.id}>
                  <td><span className={ops.ref}>{l.number}</span></td>
                  <td className={styles.hideSm}>{l.source_ref}</td>
                  <td className={styles.hideSm}>{l.customer}</td>
                  <td><PickPill status={l.status} /></td>
                  <td><div className="row-actions"><Link className="button small" aria-label={`${l.status === 'open' ? 'Pick' : l.status === 'picked' ? 'Pack' : l.status === 'packed' ? 'Ship' : 'Open'} ${l.number}`} href={`/dashboard/inventory/shipping/${l.id}`}>{l.status === 'open' ? 'Pick' : l.status === 'picked' ? 'Pack' : l.status === 'packed' ? 'Ship' : 'Open'}</Link></div></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>
    </div>
  );
}
