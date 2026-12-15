import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Asset Care (migration 5870): maintenance due on vehicles and plant, repair-or-replace verdicts from repair spend against
// book value, and fixed assets about to finish depreciating. Owners, admins and accountants only; for anyone else, or before
// 5870 is applied, nothing is drawn.

type Due = { source: 'vehicle' | 'equipment'; item_id: string; name: string; what: string; due_on: string | null; days_left: number | null; km_left: number | null; hours_left: number | null; overdue: boolean };
type Verdict = { asset_id: string; name: string; items: string; verdict: 'replace' | 'watch'; reason: string; repair_spend: number; book_value: number };
type Ending = { asset_id: string; name: string; status: 'ends_soon' | 'at_salvage'; ends_on: string | null; book_value: number };
type Care = {
  currency: string; sentence: string; due_count: number; overdue_count: number; due: Due[];
  replace_count: number; watch_count: number; verdicts: Verdict[]; unjudged_items: number; unjudged_spend: number;
  ending_soon_count: number; at_salvage_count: number; ending: Ending[];
};

const dueText = (d: Due) => {
  const parts: string[] = [];
  if (d.due_on) parts.push(d.days_left != null && d.days_left < 0 ? `${-d.days_left} days overdue` : d.days_left === 0 ? 'due today' : `due in ${d.days_left} days`);
  if (d.km_left != null && d.km_left <= 500) parts.push(d.km_left < 0 ? `${-d.km_left} km past` : `${d.km_left} km left`);
  if (d.hours_left != null && d.hours_left <= 25) parts.push(d.hours_left < 0 ? `${-d.hours_left} h past` : `${d.hours_left} h left`);
  return parts.join(', ');
};

export default function AssetCare({ tenant }: { tenant: string }) {
  const [c, setC] = useState<Care | null>(null);

  useEffect(() => {
    let live = true;
    setC(null);
    rpc<Care>('analytics', 'asset_care').then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, [tenant]);

  if (!c) return null;
  const nothing = !c.due_count && !c.verdicts.length && !c.ending.length && !c.unjudged_items;
  if (nothing) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, c.currency);

  return (
    <section className="card stack" id="assetcare" aria-label="Asset care">
      <span><NewTag /><span className="muted">Asset care</span></span>
      <p style={{ margin: 0 }}>{c.sentence}</p>

      {!!c.due.length && (
        <div>
          <strong>Maintenance due ({c.due_count}{c.overdue_count ? `, ${c.overdue_count} overdue` : ''})</strong>
          <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>
            {c.due.slice(0, 6).map((d) => (
              <li key={`${d.source}-${d.item_id}-${d.what}`} style={{ color: d.overdue ? 'var(--danger, #b42318)' : undefined }}>
                {d.name}: {d.what.toLowerCase()}, {dueText(d)}
              </li>
            ))}
          </ul>
        </div>
      )}

      {!!c.verdicts.length && (
        <div>
          <strong>Repair or replace</strong>
          <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>
            {c.verdicts.slice(0, 6).map((v) => (
              <li key={v.asset_id}>
                <span style={{ color: v.verdict === 'replace' ? 'var(--danger, #b42318)' : 'var(--warn, #b54708)', fontWeight: 600 }}>
                  {v.verdict === 'replace' ? 'Replace' : 'Watch'}
                </span>{' '}
                {v.name}: {m(v.repair_spend)} of repairs in 12 months against a book value of {m(v.book_value)}
              </li>
            ))}
          </ul>
          <p className="muted" style={{ margin: '4px 0 0' }}>
            Replace: repairs are at least 50% of book value over 2 or more jobs, or at least 100% in total. Watch: at least 25%.
          </p>
        </div>
      )}
      {c.unjudged_items > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          {c.unjudged_items} vehicle{c.unjudged_items === 1 ? '' : 's'} or machine{c.unjudged_items === 1 ? '' : 's'} with {m(c.unjudged_spend)} of repairs
          cannot be judged yet: put the registration or serial number in the name of its fixed asset.
        </p>
      )}

      {!!c.ending.length && (
        <div>
          <strong>Finishing depreciation</strong>
          <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>
            {c.ending.slice(0, 5).map((e) => (
              <li key={e.asset_id}>
                {e.name}: {e.status === 'at_salvage' ? 'fully depreciated and still in use' : `depreciation ends ${e.ends_on}`}
              </li>
            ))}
          </ul>
        </div>
      )}
    </section>
  );
}
