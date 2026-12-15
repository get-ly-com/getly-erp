import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Stock vs ledger value (migration 7170): stock on hand against the 1400 stock account, with the likely cause of each part of
// the difference. Owners, admins and accountants only; for anyone else, with no stock, or before 7170 is applied, nothing is drawn.

type Cause = { code: string; label: string; count: number; effect: number; examples: string[] };
type Result = {
  currency: string; has_stock: boolean; account?: string; register?: number; ledger?: number; difference?: number;
  differs: boolean; causes: Cause[]; not_explained?: number | null; sentence: string;
};

const m = (v: number | null | undefined) => (v === null || v === undefined ? 'n/a' : money(Number(v)));

export default function StockLedgerCard({ tenant = '' }: { tenant?: string }) {
  const [r, setR] = useState<Result | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Result>('analytics', 'stock_ledger_value').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || !r.has_stock) return null;

  return (
    <section className="card stack" id="stock-ledger" aria-label="Stock value against the ledger">
      <span className="muted">Stock value against the ledger</span>
      <strong style={{ color: r.differs ? 'var(--danger, #b42318)' : 'var(--ok, #067647)' }}>
        {r.differs ? `Differs by ${m(r.difference)}` : 'Stock and ledger agree'}
      </strong>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      <div style={{ overflowX: 'auto' }}>
        <table>
          <tbody>
            <tr><td>Stock on hand</td><td className="num">{m(r.register)}</td></tr>
            <tr><td>Ledger {r.account}</td><td className="num">{m(r.ledger)}</td></tr>
            <tr><td>Difference</td><td className="num">{r.differs ? m(r.difference) : '-'}</td></tr>
          </tbody>
        </table>
      </div>
      {r.causes.map((c) => (
        <p key={c.code} style={{ margin: 0 }}>
          {c.label}: {c.count}, effect {m(c.effect)}{c.examples.length ? ` (${c.examples.join(', ')})` : ''}
        </p>
      ))}
      {r.differs && Math.abs(r.not_explained || 0) >= 0.5 && (
        <p className="muted" style={{ margin: 0 }}>Not explained by these rules (other postings or opening balances): {m(r.not_explained)}.</p>
      )}
    </section>
  );
}
