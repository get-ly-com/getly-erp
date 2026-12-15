import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Stock transfer gaps (migration 7040): transfers sent and not received, or received short, with their value at cost,
// and the routes that keep closing short. Before 7040 is applied, or if the user cannot read stock, nothing is drawn.

type Gap = {
  id: string; number: number; from_name: string; to_name: string; kind: 'not_received' | 'short';
  days_out: number; units: number; value: number; expected_on: string | null;
};
type Route = { from_name: string; to_name: string; closed: number; closed_short: number; returned_units: number; lost_units: number };
type Gaps = {
  currency: string; sentence: string;
  totals: { transfers: number; not_received: number; short: number; units: number; value: number };
  transfers: Gap[]; routes: Route[];
};

export default function TransferGaps({ tenant }: { tenant: string }) {
  const [g, setG] = useState<Gaps | null>(null);

  useEffect(() => {
    let live = true;
    setG(null);
    rpc<Gaps>('analytics', 'transfer_gaps').then((d) => live && setG(d)).catch(() => live && setG(null));
    return () => { live = false; };
  }, [tenant]);

  if (!g || (!g.totals.transfers && !g.routes.length)) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, g.currency);

  return (
    <section className="card stack" id="transfer-gaps" aria-label="Stock transfer gaps">
      <span className="muted">Transfer gaps</span>
      {g.totals.transfers > 0 && <strong style={{ fontSize: 24, color: 'var(--danger, #b42318)' }}>{m(g.totals.value)} not arrived</strong>}
      <p style={{ margin: 0 }}>{g.sentence}</p>
      {g.transfers.length > 0 && (
        <ul className="plain" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
          {g.transfers.slice(0, 5).map((t) => (
            <li key={t.id} style={{ padding: '4px 0' }}>
              <Link href={`/dashboard/inventory/transfers?id=${t.id}`}>Transfer {t.number}</Link>{' '}
              {t.from_name} → {t.to_name}: {t.kind === 'short' ? 'received short' : 'not received'}, {t.units} {t.units === 1 ? 'unit' : 'units'} ({m(t.value)}),
              {' '}sent {t.days_out} {t.days_out === 1 ? 'day' : 'days'} ago
            </li>
          ))}
        </ul>
      )}
      {g.routes.length > 0 && (
        <p className="muted small" style={{ margin: 0 }}>
          Routes closing short in the last 180 days:{' '}
          {g.routes.slice(0, 3).map((r) => `${r.from_name} → ${r.to_name} ${r.closed_short} of ${r.closed} (${r.lost_units} lost, ${r.returned_units} sent back)`).join('; ')}
        </p>
      )}
    </section>
  );
}
