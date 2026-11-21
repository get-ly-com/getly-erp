import Link from 'next/link';
import { useEffect, useState } from 'react';
import Drawer from '@/components/Drawer';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import c from '@/styles/ceo.module.css';

// Root cause behind one CFO/COO alert (migration 939): the records behind the number, grouped by supplier,
// technician, product, stage or age, with where they concentrate said in plain words and the first steps.

type Row = { label: string; n: number; value: number | null; share: number };
type Cause = {
  metric: string; title: string; count: number; base: string; total: number | null; findings: string[];
  groups: { by: string; rows: Row[] }[];
  records: { label: string; detail: string; age: number | null; value?: number | null; link: string }[];
  steps: string[];
};

export default function RootCause({ metric, onClose }: { metric: string | null; onClose: () => void }) {
  const [data, setData] = useState<Cause | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    if (!metric) return;
    setData(null); setError('');
    rpc<Cause>('analytics', 'ops_cause', { p_metric: metric }).then(setData).catch((e) => setError(e.message));
  }, [metric]);

  const byValue = !!data && data.total !== null && data.total !== undefined;
  return (
    <Drawer open={!!metric} title={data ? `Why: ${data.title}` : 'Why?'} onClose={onClose} width={760}
      subtitle={data ? `${data.count} record${data.count === 1 ? '' : 's'}${byValue ? `, ${money(data.total, data.base)}` : ''} · grouped by rules, from your own records` : 'Looking at the records behind this number'}>
      {error ? <ErrorNotice message={error} /> : !data ? <SkeletonStats /> : data.count === 0 ? <p className="muted">Nothing behind this number right now. It has cleared.</p> : (
        <div className="stack">
          {data.findings.length > 0 && (
            <section className="card" aria-label="What the records show">
              <h3 style={{ marginTop: 0 }}>What the records show</h3>
              <ul style={{ margin: 0, paddingLeft: 18 }}>{data.findings.map((f) => <li key={f}>{f}</li>)}</ul>
            </section>
          )}
          {data.steps.length > 0 && (
            <section className="card" aria-label="First steps">
              <h3 style={{ marginTop: 0 }}>First steps</h3>
              <ol className={c.steps}>{data.steps.map((s) => <li key={s}>{s}</li>)}</ol>
            </section>
          )}
          {data.groups.filter((g) => g.rows.length > 0).map((g) => (
            <section key={g.by} className="card" aria-label={`By ${g.by.toLowerCase()}`}>
              <h3 style={{ marginTop: 0 }}>By {g.by.toLowerCase()}</h3>
              {g.rows.slice(0, 6).map((r) => (
                <div key={r.label} style={{ display: 'grid', gridTemplateColumns: 'minmax(0,1fr) auto', gap: 8, alignItems: 'center', margin: '6px 0' }}>
                  <div style={{ minWidth: 0 }}>
                    <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8 }}>
                      <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{r.label}</span>
                      <span className="muted small">{r.share}%</span>
                    </div>
                    <div style={{ height: 6, borderRadius: 3, background: 'var(--sunken)', overflow: 'hidden', marginTop: 3 }}>
                      <div style={{ width: `${r.share}%`, height: '100%', background: 'var(--accent)' }} />
                    </div>
                  </div>
                  <span className="small" style={{ minWidth: 90, textAlign: 'right' }}>{byValue ? money(r.value, data.base) : `${r.n}`}</span>
                </div>
              ))}
            </section>
          ))}
          <section className="card" aria-label="The records">
            <h3 style={{ marginTop: 0 }}>The records{data.count > data.records.length ? ` (largest ${data.records.length} of ${data.count})` : ''}</h3>
            <div className={c.tableBox}>
              <table>
                <thead><tr><th>Record</th><th>Detail</th><th className="num">Days</th>{byValue && <th className="num">Amount</th>}</tr></thead>
                <tbody>
                  {data.records.map((r, i) => (
                    <tr key={`${r.label}-${i}`}>
                      <td className="wrap"><Link href={r.link}>{r.label}</Link></td>
                      <td className="wrap">{r.detail}</td>
                      <td className="num">{r.age ?? '—'}</td>
                      {byValue && <td className="num">{money(r.value ?? 0, data.base)}</td>}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
        </div>
      )}
    </Drawer>
  );
}
