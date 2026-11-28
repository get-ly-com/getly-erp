import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import { amount } from '@/components/ShopNav';
import { rpc } from '@/lib/db';
import s from '@/styles/shop.module.css';

// Listing check: what a shopper would trip over in the online shop today (commerce.listing_check, migration 1616).
// Rules only: zero prices, prices under cost, sold out, late pre-orders, empty collections, no way to pay.
// Hides itself if the check fails to load (for example before the migration is applied).
type Issue = {
  key: string; severity: 'danger' | 'warn' | 'info'; title: string; line: string; href: string; cta: string; count: number;
  items: { id: string; name: string; price?: number | null; cost?: number | null; ships_on?: string | null }[];
};
type Check = { shop_saved: boolean; online_products: number; issues: Issue[]; danger: number; warn: number; info: number };

const DOT: Record<Issue['severity'], string> = { danger: s.dangerDot, warn: s.warnDot, info: '' };

export default function ShopListingCheck({ currency }: { currency?: string }) {
  const [data, setData] = useState<Check | null>(null);
  const [failed, setFailed] = useState(false);

  const load = useCallback(async () => {
    try {
      setData(await rpc('commerce', 'listing_check'));
      setFailed(false);
    } catch {
      setFailed(true);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  if (failed || !data || !data.shop_saved || !Array.isArray(data.issues)) return null;
  if (data.online_products === 0 && data.issues.length === 0) return null;

  const shopper = data.danger + data.warn;
  return (
    <section className="card" aria-labelledby="listing-check-h">
      <div className={s.setupHead}>
        <h2 id="listing-check-h">Listing check</h2>
        <span className="muted small">
          {data.online_products === 1 ? '1 product' : `${data.online_products} products`} on sale online
          {' · '}<button type="button" className="link small" onClick={load}>Check again</button>
        </span>
      </div>
      {data.issues.length === 0 ? (
        <EmptyState compact tone="done" icon="check" title="Nothing for shoppers to trip over"
          line="Every product online has a price above cost, stock or pre-orders, a photo and a description, and shoppers have a way to pay." />
      ) : (
        <>
          <p className="muted small" style={{ margin: '0 0 var(--s-2)' }}>
            {shopper > 0
              ? `${shopper} ${shopper === 1 ? 'thing stops' : 'things stop'} shoppers or cost you money. Fix the red ones first.`
              : 'Nothing is stopping shoppers. A few listings could be clearer.'}
          </p>
          <ul className={s.attention}>
            {data.issues.map((it) => (
              <li key={it.key}>
                <span style={{ display: 'block' }}>
                  <span style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap' }}>
                    <span className={DOT[it.severity]}>
                      <strong>{it.title}</strong>
                      {it.items.length > 0 && <span className="muted small"> · {it.count}</span>}
                    </span>
                    <Link href={it.href} className="small">{it.cta} &rarr;</Link>
                  </span>
                  <span className="muted small" style={{ display: 'block', marginTop: 2 }}>{it.line}</span>
                  {it.items.length > 0 && (
                    <details className="small" style={{ marginTop: 4 }}>
                      <summary>{it.count === 1 ? 'Show which one' : `Show which ${it.count}`}</summary>
                      <ul className={s.rows}>
                        {it.items.map((row) => (
                          <li key={row.id}>
                            <span>{row.name}</span>
                            {row.cost != null && row.price != null && (
                              <span className={`${s.num} muted`}>{amount(row.price, currency)} vs cost {amount(row.cost, currency)}</span>
                            )}
                            {row.ships_on && <span className={`${s.num} muted`}>was due {new Date(`${row.ships_on}T12:00:00`).toLocaleDateString()}</span>}
                          </li>
                        ))}
                        {it.count > it.items.length && <li><span className="muted">and {it.count - it.items.length} more</span></li>}
                      </ul>
                    </details>
                  )}
                </span>
              </li>
            ))}
          </ul>
        </>
      )}
    </section>
  );
}
