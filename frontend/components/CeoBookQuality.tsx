import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import c from '@/styles/ceo.module.css';

// "Can you trust these numbers?" (migration 932): 18 rule-based checks on the books with a score.
// Shown at the top of the CEO view so nobody acts on numbers that are off without knowing it.

type Check = { key: string; area: string; title: string; status: 'ok' | 'warn' | 'fail' | 'info'; count: number | null; impact: number | null;
  finding: string; examples: Record<string, any>[] | null; link: string };
type Quality = { score: number; grade: string; checked: number; fails: number; warns: number; base: string; checks: Check[]; checked_at: string };

const LABEL: Record<Check['status'], { text: string; cls: string }> = {
  fail: { text: 'Fix now', cls: 'overdue' }, warn: { text: 'Check', cls: 'pending' }, info: { text: 'Note', cls: 'info' }, ok: { text: 'OK', cls: 'done' }
};

export default function CeoBookQuality() {
  const [q, setQ] = useState<Quality | null>(null);
  const [all, setAll] = useState(false);
  const [open, setOpen] = useState<string | null>(null);
  useEffect(() => { rpc<Quality>('analytics', 'ceo_book_quality').then(setQ).catch(() => setQ(null)); }, []);
  if (!q) return null;
  const issues = q.checks.filter((x) => x.status !== 'ok');
  const shown = all ? q.checks : issues;
  const tone = q.fails > 0 ? 'var(--danger-soft)' : q.warns > 0 ? 'var(--warn-soft)' : 'var(--good-soft)';
  return (
    <section className="card" style={{ background: tone }} aria-label="Book quality">
      <div className={c.sectionHead}>
        <h2 style={{ margin: 0, fontSize: 'var(--text-md)' }}>
          Can you trust these numbers? <span style={{ fontWeight: 700 }}>{q.score} / 100</span> <span className="muted small">({q.grade})</span>
        </h2>
        <span className="muted small">{q.checked} checks on your books, rules only</span>
      </div>
      <p className="small" style={{ margin: '6px 0 0' }}>
        {q.fails > 0 ? `${q.fails} serious issue${q.fails === 1 ? '' : 's'} make the numbers below unreliable until fixed.`
          : q.warns > 0 ? `${q.warns} thing${q.warns === 1 ? '' : 's'} to check: the numbers below may be somewhat off.`
            : 'No problems found. The numbers below rest on clean books.'}
      </p>
      {shown.length > 0 && (
        <ul className={c.history} style={{ marginTop: 10 }}>
          {shown.map((x) => (
            <li key={x.key} style={{ display: 'grid', gridTemplateColumns: 'auto 1fr auto', gap: 8, alignItems: 'start' }}>
              <span className={`badge ${LABEL[x.status].cls}`}>{LABEL[x.status].text}</span>
              <span>
                <b>{x.title}.</b> {x.finding}
                {x.examples && x.examples.length > 0 && x.status !== 'ok' && (
                  <>
                    {' '}<button type="button" className="link" onClick={() => setOpen(open === x.key ? null : x.key)}>{open === x.key ? 'Hide examples' : 'Examples'}</button>
                    {open === x.key && (
                      <span className="muted small" style={{ display: 'block', marginTop: 4 }}>
                        {x.examples.map((e, i) => <span key={i} style={{ display: 'block' }}>{Object.entries(e).filter(([, v]) => v !== null && v !== '').map(([k, v]) => `${k}: ${typeof v === 'number' && /amount|over|balance|difference/.test(k) ? money(v, q.base) : v}`).join(' · ')}</span>)}
                      </span>
                    )}
                  </>
                )}
              </span>
              <span style={{ display: 'flex', gap: 8, alignItems: 'center', whiteSpace: 'nowrap' }}>
                {x.status !== 'ok' && Number(x.impact) > 0 && <span className="small">{money(x.impact, q.base)}</span>}
                {x.status !== 'ok' && <Link className="btn ghost small" href={x.link}>Fix</Link>}
              </span>
            </li>
          ))}
        </ul>
      )}
      <p className="muted small" style={{ margin: '8px 0 0' }}>
        <button type="button" className="link" onClick={() => setAll(!all)}>{all ? 'Show only issues' : `Show all ${q.checked} checks`}</button>
        {' · '}Checked {new Date(q.checked_at).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })}
      </p>
    </section>
  );
}
