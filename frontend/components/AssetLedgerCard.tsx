import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Asset register vs ledger (migration 6690): per asset class, the fixed asset register against the general ledger
// balances, with the likely cause of each difference. Owners, admins and accountants only; for anyone else, when there
// are no fixed assets, or before 6690 is applied, nothing is drawn.

type Cause = { code: string; label: string; count: number; cost_effect: number | null; accumulated_effect: number | null; assets: string[] };
type Trio = { cost: number | null; accumulated: number | null; book: number | null };
type Klass = {
  asset_account: string; accumulated_accounts: string; accumulated_shared: boolean; assets: number; status: 'match' | 'differs';
  register: Trio; ledger: Trio; difference: Trio; causes: Cause[];
  not_explained: { cost: number | null; accumulated: number | null };
  depreciation_due: { amount: number; assets: number };
};
type Result = { currency: string; class_count: number; differing_classes: number; depreciation_due: number; sentence: string; classes: Klass[] };

const m = (v: number | null | undefined) => (v === null || v === undefined ? 'n/a' : money(Number(v)));
const gap = (v: number | null | undefined) => (v === null || v === undefined || Math.abs(Number(v)) < 0.5 ? '-' : money(Number(v)));

export default function AssetLedgerCard({ tenant = '' }: { tenant?: string }) {
  const [r, setR] = useState<Result | null>(null);

  useEffect(() => {
    let live = true;
    setR(null);
    rpc<Result>('analytics', 'asset_register_ledger').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, [tenant]);

  if (!r || !r.class_count) return null;
  const bad = r.differing_classes > 0;

  return (
    <section className="card stack" id="asset-ledger" aria-label="Asset register against the ledger">
      <span><NewTag /><span className="muted">Asset register against the ledger</span></span>
      <strong style={{ color: bad ? 'var(--danger, #b42318)' : 'var(--ok, #067647)' }}>
        {bad ? `${r.differing_classes} of ${r.class_count} asset classes differ` : 'Register and ledger agree'}
      </strong>
      <p style={{ margin: 0 }}>{r.sentence}</p>
      {r.classes.map((c) => (
        <div key={c.asset_account} className="stack" style={{ borderTop: '1px solid var(--border, #e4e7ec)', paddingTop: 8 }}>
          <strong>{c.asset_account}{c.status === 'match' ? ' (agrees)' : ''}</strong>
          <div style={{ overflowX: 'auto' }}>
            <table>
              <thead><tr><th></th><th className="num">Register</th><th className="num">Ledger</th><th className="num">Difference</th></tr></thead>
              <tbody>
                <tr><td>Cost</td><td className="num">{m(c.register.cost)}</td><td className="num">{m(c.ledger.cost)}</td><td className="num">{gap(c.difference.cost)}</td></tr>
                <tr><td>Accumulated depreciation</td><td className="num">{m(c.register.accumulated)}</td><td className="num">{m(c.ledger.accumulated)}</td><td className="num">{gap(c.difference.accumulated)}</td></tr>
                <tr><td>Book value</td><td className="num">{m(c.register.book)}</td><td className="num">{m(c.ledger.book)}</td><td className="num">{gap(c.difference.book)}</td></tr>
              </tbody>
            </table>
          </div>
          {c.accumulated_shared && <p className="muted" style={{ margin: 0 }}>Accumulated depreciation account {c.accumulated_accounts} is shared with another class, so only cost is compared.</p>}
          {c.causes.map((x) => (
            <p key={x.code} style={{ margin: 0 }}>
              {x.label}: {x.count} asset{x.count === 1 ? '' : 's'}
              {x.cost_effect ? `, cost ${m(x.cost_effect)}` : ''}{x.accumulated_effect ? `, depreciation ${m(x.accumulated_effect)}` : ''}
              {x.assets.length ? ` (${x.assets.join(', ')})` : ''}
            </p>
          ))}
          {c.status === 'differs' && (Math.abs(c.not_explained.cost || 0) >= 0.5 || Math.abs(c.not_explained.accumulated || 0) >= 0.5) && (
            <p className="muted" style={{ margin: 0 }}>
              Not explained by the register (manual journals or opening balances): cost {gap(c.not_explained.cost)}, depreciation {gap(c.not_explained.accumulated)}.
            </p>
          )}
          {c.depreciation_due.amount >= 0.5 && (
            <p className="muted" style={{ margin: 0 }}>
              Depreciation due but not run: about {m(c.depreciation_due.amount)} on {c.depreciation_due.assets} asset{c.depreciation_due.assets === 1 ? '' : 's'}. Book value is too high in both books until it is run.
            </p>
          )}
        </div>
      ))}
    </section>
  );
}
