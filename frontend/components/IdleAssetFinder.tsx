import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Idle Asset Finder (migration 6550): fixed assets still on the books that no tracked vehicle or machine is using, with the book
// value tied up in each. Owners, admins and accountants only; for anyone else, or before 6550 is applied, nothing is drawn.

type Idle = {
  asset_id: string; name: string; verdict: 'sell' | 'review'; items: string; out_of_service: boolean;
  months_idle: number; book_value: number; monthly_depreciation: number; reason: string;
};
type Finder = {
  currency: string; sentence: string; idle_count: number; sell_count: number; review_count: number;
  idle_book_value: number; monthly_depreciation: number; untracked_count: number; assets: Idle[];
};

export default function IdleAssetFinder() {
  const account = useAccount();
  const tenant = account?.tenantId;
  const isManager = account?.isManager;
  const [f, setF] = useState<Finder | null>(null);

  useEffect(() => {
    if (!tenant || !isManager) return;
    let live = true;
    setF(null);
    rpc<Finder>('analytics', 'idle_asset_finder').then((d) => live && setF(d)).catch(() => live && setF(null));
    return () => { live = false; };
  }, [tenant, isManager]);

  if (!tenant || !isManager || !f || !f.idle_count) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, f.currency);

  return (
    <section className="card stack" id="idleassets" aria-label="Idle assets">
      <span><NewTag /><span className="muted">Idle assets</span></span>
      <strong style={{ fontSize: 28 }}>{m(f.idle_book_value)} sitting unused</strong>
      <p style={{ margin: 0 }}>{f.sentence}</p>
      <ul style={{ margin: 0, paddingLeft: 18 }}>
        {f.assets.slice(0, 8).map((a) => (
          <li key={a.asset_id}>
            <strong>{a.name}</strong> ({a.verdict === 'sell' ? 'sell or dispose' : 'review'}, book value {m(a.book_value)}): {a.reason}
          </li>
        ))}
      </ul>
      {f.assets.length > 8 && <p className="muted" style={{ margin: 0 }}>And {f.idle_count - 8} more.</p>}
    </section>
  );
}
