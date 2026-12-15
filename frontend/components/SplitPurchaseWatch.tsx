import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Split purchase watch (migration 7370): purchases cut into pieces that each sit under an approval limit.
// Owners, admins and accountants only; for anyone else, or before 7370 is applied, nothing is drawn.

type Doc = { id: string; ref: string | null; date: string; amount: number };
type Chain = {
  kind: 'bill' | 'po'; vendor: string; limit: number; source: string; pieces: number; total: number; over_by: number;
  largest: number; first_date: string; last_date: string; same_person: boolean; docs: Doc[]; key: string;
};
type Watch = { currency: string; days: number; gap_days: number; has_limits: boolean; chains: Chain[] };

const KIND_LABEL = { bill: 'bills', po: 'purchase orders' } as const;

export default function SplitPurchaseWatch() {
  const [w, setW] = useState<Watch | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Watch>('analytics', 'split_purchase_watch')
      .then((d) => live && setW(d))
      .catch(() => live && setW(null));
    return () => { live = false; };
  }, []);

  if (!w) return null;
  const shown = w.chains.slice(0, 3);

  return (
    <section className="card stack" id="split-purchases" aria-label="Split purchase watch">
      <span className="muted">Split purchases</span>
      {!w.has_limits && <p className="muted" style={{ margin: 0 }}>No approval limits are set up, so there is nothing to check.</p>}
      {w.has_limits && !shown.length && (
        <p style={{ margin: 0 }}>No purchases look split under an approval limit in the last {w.days} days.</p>
      )}
      {shown.map((c) => (
        <div key={c.key} className="stack" style={{ margin: 0 }}>
          <strong>{c.pieces} {KIND_LABEL[c.kind]} to {c.vendor} add up to {money(c.total, w.currency)}</strong>
          <span className="muted">
            Each is under the {money(c.limit, w.currency)} approval limit, but together they are {money(c.over_by, w.currency)} over it.
            Largest piece {money(c.largest, w.currency)}, {formatDate(c.first_date)} to {formatDate(c.last_date)}.
            {c.same_person ? ' All raised by one person.' : ''}
          </span>
          <span className="muted">{c.docs.map((d) => `${d.ref || 'no ref'} ${money(d.amount, w.currency)}`).join(', ')}</span>
        </div>
      ))}
      {w.chains.length > shown.length && (
        <span className="muted">{w.chains.length - shown.length} more in this list.</span>
      )}
    </section>
  );
}
