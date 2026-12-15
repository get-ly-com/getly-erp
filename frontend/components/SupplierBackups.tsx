import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Supplier scorecard add-on (5610). The score and its three measures are the ones in the table above
// (procure.supplier_scorecard). This card adds what that table lacks: credit notes, price rises on bills (Price rises,
// 5400), the change since a week or more ago, and the best backup suppliers that billed the same items.
// Hides for roles without access, and until 5610 is applied.

type Backup = { vendor_id: string; name: string; score: number; risk: string | null; shared_items: number };
type Supplier = {
  vendor_id: string; name: string; score: number | null; risk: string | null; spend: number; billed: number;
  credit_notes: number; credited: number; credit_pct: number | null;
  rising_items: number; worst_rise_pct: number | null; worst_item: string | null; rise_cost_next_year: number;
  prev_score: number | null; prev_date: string | null; change: number | null; backups: Backup[];
};
type Board = {
  base: string; suppliers: Supplier[];
  summary: { scored: number; red: number; yellow: number; green: number; spend_on_red: number; credited: number;
    rise_cost_next_year: number; with_backup: number };
};

const TONE: Record<string, string> = { red: 'failed', yellow: 'pending', green: 'paid' };

export default function SupplierBackups() {
  const [b, setB] = useState<Board | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => { rpc<Board>('analytics', 'supplier_score_board', {}).then(setB).catch(() => setB(null)); }, []);
  if (!b || b.suppliers.length === 0) return null;

  const s = b.summary;
  const shown = all ? b.suppliers : b.suppliers.filter((x) => x.risk === 'red' || x.risk === 'yellow' || x.credited > 0 || x.rising_items > 0);

  return (
    <section className="card" id="backups">
      <h3 style={{ marginTop: 0 }}><NewTag />Backups, credit notes and price rises</h3>
      <p className="muted" style={{ marginTop: 0 }}>
        Last 12 months. Backups are other suppliers who billed you for the same items, best score first.
        You get a warning when a supplier turns red or loses 15 points.
      </p>
      <p className="small">
        <b className={s.red > 0 ? 'text-danger' : ''}>{s.red}</b> red ({money(s.spend_on_red, b.base)} spent) ·{' '}
        <b>{s.with_backup}</b> of them with a backup ·{' '}
        credit notes <b>{money(s.credited, b.base)}</b> ·{' '}
        price rises on bills would cost <b>{money(s.rise_cost_next_year, b.base)}</b> over the next year
      </p>
      <div className="table-wrap"><table>
        <thead><tr><th>Supplier</th><th className="num">Score</th><th className="num">Change</th><th className="num">Credit notes</th>
          <th>Price rises</th><th>Backups (same items)</th></tr></thead>
        <tbody>{shown.map((x) => (
          <tr key={x.vendor_id}>
            <td><Link href="/dashboard/accounting/vendors">{x.name}</Link>
              <div className="muted small">{money(x.spend, b.base)} spent</div></td>
            <td className="num">{x.score == null ? <span className="muted">no data</span>
              : <span className={`badge ${TONE[x.risk ?? ''] ?? ''}`}>{Math.round(x.score)}</span>}</td>
            <td className="num">{x.change == null ? <span className="muted">—</span>
              : <span className={x.change <= -15 ? 'text-danger' : ''} title={x.prev_date ? `Against ${formatDate(x.prev_date)}` : undefined}>
                {x.change > 0 ? '+' : ''}{x.change}</span>}</td>
            <td className="num">{x.credit_notes > 0
              ? <>{money(x.credited, b.base)}<div className="muted small">{x.credit_pct}% of billed</div></> : <span className="muted">—</span>}</td>
            <td>{x.rising_items > 0
              ? <>{x.worst_item} +{x.worst_rise_pct}%<div className="muted small">{x.rising_items} item{x.rising_items === 1 ? '' : 's'}, {money(x.rise_cost_next_year, b.base)} a year</div></>
              : <span className="muted">—</span>}</td>
            <td>{x.backups.length === 0 ? <span className="muted">none yet</span> : x.backups.map((k) => (
              <div key={k.vendor_id} className="small">{k.name} <b>{Math.round(k.score)}</b>
                <span className="muted"> · {k.shared_items} shared item{k.shared_items === 1 ? '' : 's'}</span></div>))}</td>
          </tr>
        ))}</tbody>
      </table></div>
      {!all && b.suppliers.length > shown.length && (
        <p className="small"><button type="button" className="link" onClick={() => setAll(true)}>Show all {b.suppliers.length} suppliers</button></p>
      )}
    </section>
  );
}
