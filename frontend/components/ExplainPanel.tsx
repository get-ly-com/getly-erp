import { useEffect, useState } from 'react';
import { createPortal } from 'react-dom';
import Drawer from '@/components/Drawer';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { SkeletonStats } from '@/components/Skeleton';
import { ExplainItem, explainModule, ModuleExplain, STATUS_TEXT } from '@/lib/explain';

// "Why?" for any module: what each number means for this company, whether it is on target for its
// industry, what changed, what to do, and what its country's rules ask of it. Fixed rules, no AI.
//   <ExplainButton module="crm" />

const SEVERITY: Record<string, string> = { act: 'overdue', watch: 'pending', info: 'info' };

function Item({ item }: { item: ExplainItem }) {
  const s = STATUS_TEXT[item.status] || STATUS_TEXT.info;
  return (
    <li className="card" style={{ padding: 'var(--space-3, 12px)' }}>
      <div style={{ display: 'flex', gap: 8, alignItems: 'baseline', justifyContent: 'space-between', flexWrap: 'wrap' }}>
        <strong>{item.label}</strong>
        <span style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
          {item.industry_kpi && <span className="badge info" title="One of the key numbers for your industry">Industry KPI</span>}
          <span className={`badge ${s.cls}`}>{s.text}</span>
        </span>
      </div>
      <p style={{ margin: '6px 0' }}>{item.headline}</p>
      {item.why.filter(Boolean).length > 0 && (
        <ul className="muted small" style={{ margin: '4px 0 0', paddingLeft: 18 }}>
          {item.why.filter(Boolean).map((w) => <li key={w}>{w}</li>)}
        </ul>
      )}
      {item.next.length > 0 && (
        <div style={{ marginTop: 8 }}>
          <span className="stat-label">What to do</span>
          <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>{item.next.map((n) => <li key={n}>{n}</li>)}</ul>
        </div>
      )}
    </li>
  );
}

export function ExplainPanel({ module, open, onClose }: { module: string; open: boolean; onClose: () => void }) {
  const [data, setData] = useState<ModuleExplain | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!open) return;
    let live = true;
    setData(null); setError('');
    explainModule(module).then((d) => { if (live) setData(d); }).catch((err) => { if (live) setError(err.message || 'Could not load the explanation'); });
    return () => { live = false; };
  }, [module, open]);

  const ctx = data?.context;
  const where = [ctx?.industry, ctx?.country_name].filter(Boolean).join(' · ');

  return (
    <Drawer open={open} title={data ? `Why: ${data.name}` : 'Why'} subtitle={where || 'What the numbers here mean for you'} onClose={onClose} width={680}>
      {error ? <ErrorNotice message={error} /> : !data ? <SkeletonStats /> : (
        <div className="stack">
          <p style={{ fontSize: '1.05em', margin: 0 }}><strong>{data.summary}</strong></p>

          {data.notes.length > 0 && (
            <ul style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 6 }}>
              {data.notes.map((n) => (
                <li key={n.text} style={{ display: 'flex', gap: 8, alignItems: 'baseline' }}>
                  {n.severity !== 'info' && (
                    <span className={`badge ${n.severity === 'good' ? 'done' : SEVERITY[n.severity] || 'info'}`} style={{ flex: 'none' }}>
                      {n.severity === 'act' ? 'Act on it' : n.severity === 'watch' ? 'Watch' : 'On target'}
                    </span>
                  )}
                  <span>{n.text}</span>
                </li>
              ))}
            </ul>
          )}

          {data.overdue.length > 0 && (
            <div className="card" style={{ background: 'var(--warn-soft)' }}>
              <span className="stat-label">Past their date</span>
              <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>{data.overdue.map((o) => <li key={o.table}>{o.text}</li>)}</ul>
            </div>
          )}

          {data.items.length > 0 && (
            <div>
              <span className="stat-label">Your numbers</span>
              <ul style={{ listStyle: 'none', padding: 0, margin: '6px 0 0', display: 'grid', gap: 8 }}>
                {data.items.map((i) => <Item key={i.measure} item={i} />)}
              </ul>
            </div>
          )}

          {data.country_checks.length > 0 && (
            <div>
              <span className="stat-label">{ctx?.country_name ? `Rules in ${ctx.country_name}` : 'Country rules'}</span>
              <ul style={{ listStyle: 'none', padding: 0, margin: '6px 0 0', display: 'grid', gap: 6 }}>
                {data.country_checks.map((c, n) => (
                  <li key={`${c.topic}-${n}`} style={{ display: 'flex', gap: 8, alignItems: 'baseline' }}>
                    <span className={`badge ${SEVERITY[c.severity] || 'info'}`} style={{ flex: 'none', textTransform: 'capitalize' }}>{c.topic}</span>
                    <span>{c.text}</span>
                  </li>
                ))}
              </ul>
            </div>
          )}

          <p className="muted small">{data.rules}</p>
        </div>
      )}
    </Drawer>
  );
}

export default function ExplainButton({ module, label = 'Why?' }: { module: string; label?: string }) {
  const [open, setOpen] = useState(false);
  const [mounted, setMounted] = useState(false);
  useEffect(() => setMounted(true), []);
  const title = 'What the numbers on this screen mean, by fixed rules';
  return (
    <>
      <button type="button" className="button ghost explain-button" title={title} onClick={() => setOpen(true)}>
        <Icon name="info" size={16} />
        <span className="explain-label">{label}</span>
      </button>
      {/* Phones: a floating copy, drawn on <body> so the top bar's own layer can't pin it */}
      {mounted && createPortal(
        <button type="button" className="explain-fab" title={title} aria-label={label} onClick={() => setOpen(true)}>
          <Icon name="info" size={20} />
        </button>,
        document.body
      )}
      <ExplainPanel module={module} open={open} onClose={() => setOpen(false)} />
    </>
  );
}
