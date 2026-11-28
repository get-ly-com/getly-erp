import Link from 'next/link';
import { useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import styles from '@/styles/core.module.css';

// Compares the rates this company uses with the latest country pack (migration 1603). Read only.
// Hides itself if the check is not available, so the Countries page is unchanged until 1603 is applied.

type Diff = { area: 'pack' | 'sales_tax' | 'withholding' | 'corporate_tax'; kind: 'updated' | 'missing' | 'upcoming' | 'extra' | 'different'; label: string; yours: string | null; pack: string; from?: string | null };
type Row = {
  code: string; name: string; is_home: boolean; has_pack: boolean; status: 'starter' | 'verified' | null;
  version: number | null; installed_version: number | null; updated_on: string | null; sources: number; diffs: Diff[];
};

const FIX: Record<Diff['area'], { label: string; href: string } | null> = {
  pack: null,
  sales_tax: { label: 'Open tax engine', href: '/dashboard/accounting/tax-engine' },
  withholding: { label: 'Open withholding', href: '/dashboard/accounting/withholding' },
  corporate_tax: { label: 'Open income tax', href: '/dashboard/accounting/income-tax' }
};

const what = (d: Diff) => {
  switch (d.kind) {
    case 'updated': return `The pack was corrected after you installed it (${d.yours} to ${d.pack}). Installing again keeps your existing rates, so check the lines below.`;
    case 'missing': return `The pack lists ${d.pack}; your company has no such rate.`;
    case 'upcoming': return `The pack says ${d.pack} starts on ${d.from ? formatDate(d.from) : 'a later date'}; your company has no rate for it yet.`;
    case 'extra': return `You use ${d.yours}; the latest pack ${d.pack === 'Not listed' ? 'no longer lists it' : `lists ${d.pack}`}.`;
    default: return `You use ${d.yours}; the pack says ${d.pack}.`;
  }
};

export default function CountryRuleCheck({ reloadKey }: { reloadKey?: unknown }) {
  const [rows, setRows] = useState<Row[] | null>(null);
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    rpc<Row[]>('core', 'country_rule_check').then((r) => { setRows(r || []); setFailed(false); }).catch(() => setFailed(true));
  }, [reloadKey]);

  if (failed || !rows || rows.length === 0) return null;
  const total = rows.reduce((n, r) => n + r.diffs.length, 0);

  return (
    <section className="card" id="rule-check" aria-labelledby="rule-check-title">
      <div className={styles.head}>
        <div>
          <h2 id="rule-check-title">Rule check</h2>
          <p className="muted small">
            Compares the rates your company uses with the latest country pack: sales tax, withholding and corporate tax.
            Nothing is changed for you. {total === 0 ? 'Everything matches.' : `${total} ${total === 1 ? 'thing differs' : 'things differ'}.`}
          </p>
        </div>
      </div>
      <div className="stack">
        {rows.map((r) => (
          <div key={r.code}>
            <div className={styles.packHead}>
              <strong>{r.name}{r.is_home ? ' (home)' : ''}</strong>
              <span className="small muted">
                {!r.has_pack ? 'No detailed pack yet'
                  : `${r.status === 'verified' ? 'Checked against official sources' : 'Starter pack, check before relying on it'} · ${r.sources} ${r.sources === 1 ? 'source' : 'sources'}${r.updated_on ? ` · updated ${formatDate(r.updated_on)}` : ''}`}
              </span>
            </div>
            {r.diffs.length === 0 ? (
              <p className="small muted">{r.has_pack ? 'Matches the latest pack.' : 'Nothing to compare yet.'}</p>
            ) : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Rule</th><th>Yours</th><th>Pack</th><th>What it means</th><th /></tr></thead>
                  <tbody>
                    {r.diffs.map((d, i) => (
                      <tr key={i}>
                        <td>{d.label}</td>
                        <td>{d.yours || 'None'}</td>
                        <td>{d.pack}</td>
                        <td className="small">{what(d)}</td>
                        <td>{FIX[d.area] && <Link href={FIX[d.area]!.href} className="small">{FIX[d.area]!.label}</Link>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </div>
        ))}
      </div>
      <p className="muted small">Packs can be wrong or out of date. Confirm a change with your adviser or the tax authority before you file.</p>
    </section>
  );
}
