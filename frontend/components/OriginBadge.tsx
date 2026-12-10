// Where data came from (migration 1634), so sample rows and estimates are never mistaken for real facts.
//   <OriginBadge origin={origins[id]} />  "Sample" or "Imported" next to a record; nothing for the company's own records
//   useOrigins('customer', ids)           one lookup for every row on screen
//   <EstimateBadge />                     on forecast and projected figures
//   <SampleDataBanner />                  company-level notice when the company still holds sample data
// Every piece hides itself when the lookup fails (for example before the migration is applied).
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

export type OriginKind = 'customer' | 'vendor' | 'invoice' | 'bill' | 'expense' | 'account' | 'item' | 'employee' | 'contact';
export type Origin = { kind: OriginKind; origin: 'sample' | 'imported'; detail: 'setup_sample' | 'demo_seed' | 'edited' | 'switch' | 'migration'; source: string | null };
export type Origins = Record<string, Origin>;

const CHUNK = 500;

export function useOrigins(kind: OriginKind, ids: (string | number | null | undefined)[]): Origins {
  const [origins, setOrigins] = useState<Origins>({});
  const key = ids.filter(Boolean).map(String).join(',');
  useEffect(() => {
    let live = true;
    const list = key ? key.split(',') : [];
    if (!list.length) { setOrigins({}); return () => { live = false; }; }
    const chunks: string[][] = [];
    for (let i = 0; i < list.length; i += CHUNK) chunks.push(list.slice(i, i + CHUNK));
    Promise.all(chunks.map((part) => rpc<Origins>('core', 'record_origin', { p_items: part.map((id) => ({ kind, id })) })))
      .then((parts) => { if (live) setOrigins(Object.assign({}, ...parts.map((p) => (p && typeof p === 'object' ? p : {})))); })
      .catch(() => { if (live) setOrigins({}); });
    return () => { live = false; };
  }, [kind, key]);
  return origins;
}

const SAMPLE_TITLE: Record<string, string> = {
  setup_sample: 'Sample data added from Setup. It is not a real record. Remove it from Setup before real use.',
  demo_seed: 'Sample data from the demo. It is not a real record.',
  edited: 'Some details on this record were filled in with sample values by the demo.',
};

export function OriginBadge({ origin }: { origin?: Origin | null }) {
  if (!origin) return null;
  if (origin.origin === 'sample') {
    return <> <span className="badge pending" title={SAMPLE_TITLE[origin.detail] || SAMPLE_TITLE.demo_seed}>{origin.detail === 'edited' ? 'Sample values' : 'Sample'}</span></>;
  }
  const from = origin.source ? `Imported from ${origin.source}` : 'Imported';
  return <> <span className="badge info" title={`${from}. Check it against the original system.`}>Imported</span></>;
}

export function EstimateBadge({ title = 'An estimate worked out from your records, not a recorded figure.' }: { title?: string }) {
  return (
    <span className="badge" title={title} style={{ borderColor: 'var(--border-strong)', borderStyle: 'dashed', background: 'transparent' }}>
      Estimate
    </span>
  );
}

type Summary = { has_sample: boolean; removable: number; seeded: number; edited: number };

export function SampleDataBanner() {
  const [summary, setSummary] = useState<Summary | null>(null);
  useEffect(() => {
    let live = true;
    rpc<Summary>('core', 'sample_data_summary').then((d) => { if (live) setSummary(d); }).catch(() => undefined);
    return () => { live = false; };
  }, []);
  if (!summary?.has_sample) return null;
  return (
    <div role="status" className="card" style={{ display: 'flex', flexWrap: 'wrap', gap: 12, alignItems: 'center', justifyContent: 'space-between',
      color: 'var(--text)', background: 'var(--warn-soft)', border: '1px solid color-mix(in srgb, var(--warn) 25%, transparent)', marginBottom: 16 }}>
      <div style={{ display: 'grid', gap: 4 }}>
        <strong>This company has sample data from the demo — clear it before real use.</strong>
        <span className="muted small">
          Records marked <span className="badge pending">Sample</span> are not real. Totals, reports and forecasts include them until they are cleared.
          {summary.seeded + summary.edited > 0 && ' Some sample rows were added by the demo loader; ask ErpJoy support to clear those.'}
        </span>
      </div>
      {summary.removable > 0 && <Link href="/dashboard/setup" className="button small always">Remove sample data in Setup</Link>}
    </div>
  );
}
