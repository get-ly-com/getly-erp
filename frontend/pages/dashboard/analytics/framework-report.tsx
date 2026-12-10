import Link from 'next/link';
import { useRouter } from 'next/router';
import { Fragment, useEffect, useState } from 'react';
import AddToPlan, { PlanItem } from '@/components/AddToPlan';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton, { SkeletonText } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { analyse, FwData, sameFramework } from '@/lib/frameworkReport';
import { money } from '@/lib/planning';
import d from '@/styles/strategicReview.module.css';

// Framework reports (Consulting toolkit, migration 977): one consulting-style report per framework, or all of them as a
// board pack (?f=all). Each report: the answer, key insights from that framework's own logic, what it means, the
// analysis laid out, the ranked moves from the Strategic Review that this framework supports (with Add to plan),
// and where every item came from. Fixed rules on the company's boards and books (lib/frameworkReport.ts). No AI.

type Rec = { key: string; rank: number; title: string; why: string; profit: number; cash: number; funding?: number; weeks: number; steps: string[];
  frameworks: string[]; owner: string; report?: PlanItem['report']; fkey?: string; link?: string };
type Review = { company: string; base: string; as_of: string; recommendations: Rec[]; assumptions: string[] };
type Summary = { key: string; name: string; family: string };

export default function FrameworkReportPage() {
  return <AppShell><FrameworkReports /></AppShell>;
}

function FrameworkReports() {
  const account = useAccount();
  const router = useRouter();
  const which = typeof router.query.f === 'string' ? router.query.f : '';
  const [review, setReview] = useState<Review | null>(null);
  const [fws, setFws] = useState<FwData[]>([]);
  const [total, setTotal] = useState(0);
  const [error, setError] = useState('');
  const [attempt, setAttempt] = useState(0); // bumped by Try again to fetch the report once more

  useEffect(() => {
    if (!account?.tenantId || !router.isReady || !which) return;
    let live = true;
    setFws([]); setError('');
    (async () => {
      try {
        const [rv, list] = await Promise.all([
          rpc<Review>('analytics', 'toolkit_report_cached', { p_refresh: false }),
          which === 'all' ? rpc<{ frameworks: Summary[] }>('analytics', 'frameworks').then((x) => x.frameworks.map((f) => f.key)) : Promise.resolve([which])
        ]);
        if (!live) return;
        setReview(rv); setTotal(list.length);
        // four at a time, shown as they arrive, in catalog order
        const got: FwData[] = new Array(list.length);
        for (let i = 0; i < list.length; i += 4) {
          const part = await Promise.all(list.slice(i, i + 4).map((k) => rpc<FwData>('analytics', 'framework', { p_key: k })));
          part.forEach((p, j) => { got[i + j] = p; });
          if (!live) return;
          setFws(got.filter(Boolean));
        }
      } catch (err: any) { if (live) setError(err.message); }
    })();
    return () => { live = false; };
  }, [account?.tenantId, router.isReady, which, attempt]);

  const base = review?.base || 'USD';
  const m = (v: number) => money(v, base);
  const pack = which === 'all';

  return (
    <div className="stack">
      <div className="no-print"><AnalyticsNav /></div>
      {error && <ErrorNotice message={error} onRetry={() => setAttempt((n) => n + 1)} />}
      {!which && (
        <EmptyState icon="description" title="Pick a framework first" line="Choose one on the consulting toolkit for its report, or open the board pack with every framework."
          action={{ label: 'Open the toolkit', href: '/dashboard/analytics/toolkit' }} secondary={{ label: 'Board pack: every framework', href: '/dashboard/analytics/framework-report?f=all' }} />
      )}
      {which && (!review || !fws.length) && !error && (
        <div className="card" role="status" aria-label="Writing the report">
          <p className="muted">Writing the report from your boards and books…</p>
          <Skeleton height={28} width="60%" />
          <SkeletonText lines={5} />
        </div>
      )}
      {review && fws.length > 0 && (
        <article className={d.doc}>
          <div className={`${d.bar} no-print`}>
            <Link className="btn ghost small" href={pack ? '/dashboard/analytics/toolkit' : `/dashboard/analytics/toolkit?f=${which}`}>{pack ? 'Open the toolkit' : 'Open this board'}</Link>
            <span style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
              {!pack && <Link className="btn ghost small" href="/dashboard/analytics/framework-report?f=all">Board pack: every framework</Link>}
              <Link className="btn ghost small" href="/dashboard/analytics/strategic-review">Strategic Review</Link>
              <button type="button" className="btn small" disabled={fws.length < total} onClick={() => window.print()}>{fws.length < total ? `Loading ${fws.length.toLocaleString()} of ${total.toLocaleString()}…` : 'Print or save as PDF'}</button>
            </span>
            <span className="sr-only" role="status" aria-live="polite">{fws.length < total ? `${fws.length.toLocaleString()} of ${total.toLocaleString()} frameworks ready` : `${total === 1 ? 'Report' : `All ${total.toLocaleString()} frameworks`} ready`}</span>
          </div>

          {pack && (
            <header className={d.cover}>
              <p className={d.eyebrow}>Board pack · {review.company}</p>
              <h1>{total.toLocaleString()} frameworks, one business</h1>
              <p className={d.coverMeta}>As of {new Date(review.as_of).toLocaleDateString(undefined, { day: 'numeric', month: 'long', year: 'numeric' })} · built from your boards and books · figures in {base}</p>
              <p className={d.answer}>Each page gives one framework&apos;s answer, what it means and the moves it supports. The ranked plan across all of them is in the Strategic Review.</p>
            </header>
          )}
          {pack && (
            <section className={d.section} aria-label="Contents">
              <h2><span className={d.num}>00</span> Contents</h2>
              <ol className={d.toc}>{fws.map((f) => <li key={f.key}><a href={`#fw-${f.key}`}>{f.name}</a> <span className="muted small">· {analyse(f, m).answer}</span></li>)}</ol>
            </section>
          )}

          {fws.map((fw, idx) => {
            const a = analyse(fw, m);
            const recs = review.recommendations.filter((r) => r.frameworks?.some((x) => sameFramework(fw.name, x)));
            return (
              <Fragment key={fw.key}>
                <header id={`fw-${fw.key}`} className={`${d.cover} ${pack ? d.pageBreak : ''}`}>
                  <p className={d.eyebrow}>{pack ? `${String(idx + 1).padStart(2, '0')} · ` : ''}{fw.name} · {review.company}</p>
                  <h1>{fw.name}</h1>
                  <p className={d.coverMeta}>{fw.purpose}</p>
                  <p className={d.answer}>{a.answer}</p>
                </header>

                <section className={d.section}>
                  <h2><span className={d.num}>01</span> Key insights</h2>
                  <ul className={d.insights}>{a.insights.map((t, i) => <li key={i}>{t}</li>)}</ul>
                </section>

                <section className={d.section}>
                  <h2><span className={d.num}>02</span> What it means</h2>
                  <ul className={d.insights}>{a.implications.map((t, i) => <li key={i}>{t}</li>)}</ul>
                </section>

                {a.groups.length > 0 && (
                  <section className={d.section}>
                    <h2><span className={d.num}>03</span> The analysis</h2>
                    <div className={d.cards}>
                      {a.groups.filter((g) => g.rows.length).map((g) => (
                        <div key={g.label} className={d.card}>
                          <span className={d.cardHead}><b>{g.label}</b><span className={d.src}>{g.rows.length}</span></span>
                          <ul className={d.points} style={{ listStyle: 'none', paddingLeft: 0 }}>
                            {g.rows.map((r, i) => (
                              <li key={i} style={{ paddingLeft: (r.depth || 0) * 14 }}>
                                <b style={{ color: 'var(--text)' }}>{r.title}</b>{r.value && <span className="muted"> · {r.value}</span>}{r.tag && <span className={`${d.status} ${r.tag === 'Lasting edge' ? d.good : d.info}`} style={{ marginLeft: 6 }}>{r.tag}</span>}
                                {r.note && <div>{r.note}</div>}
                              </li>
                            ))}
                          </ul>
                        </div>
                      ))}
                    </div>
                    {a.groups.every((g) => !g.rows.length) && <p className="muted small">Nothing placed yet.</p>}
                  </section>
                )}

                <section className={d.section}>
                  <h2><span className={d.num}>04</span> Moves this framework supports</h2>
                  {recs.length === 0 ? <p className="muted small">None of the ranked moves in the Strategic Review rests on this framework yet.</p> : (
                    <div className={d.recs}>
                      {recs.map((x) => (
                        <div key={x.key} className={d.rec}>
                          <span className={d.rank}>{x.rank}</span>
                          <div><p className={d.recTitle}>{x.title}</p><p className={d.recWhy}>{x.why}</p></div>
                          <div className={d.money}>
                            {x.funding ? <><b>{m(x.funding)}</b><small>to raise</small></> : x.profit > 0 ? <><b>+{m(x.profit)}</b><small>profit a year</small></> : <><b>{x.cash >= 0 ? '+' : ''}{m(x.cash)}</b><small>cash, one-off</small></>}
                          </div>
                          <div className={d.tags}>
                            <span className={d.tag}>Owner: {x.owner}</span><span className={d.tag}>First step: {x.steps[0]}</span>
                            <span className={d.planBtn}><AddToPlan item={{ report: x.report || 'strategic_review', fkey: x.fkey || x.key, title: x.title, why: x.why, steps: x.steps,
                              impact: x.funding ? null : (x.profit || Math.max(x.cash, 0) || null), link: x.link || '/dashboard/analytics/strategic-review', days: Math.min(90, Math.max(14, x.weeks * 7)) }} /></span>
                          </div>
                        </div>
                      ))}
                    </div>
                  )}
                </section>

                <section className={d.section}>
                  <h2><span className={d.num}>05</span> Where this came from</h2>
                  <p className="small" style={{ margin: 0 }}>
                    {a.source === 'board' ? `Your board: ${a.count} item${a.count === 1 ? '' : 's'} saved by your team.` : a.source === 'books' ? `Suggestions from your books (${a.count}); nothing is saved on the board yet.` : 'Nothing yet: this framework needs your input.'}
                    {' '}{fw.how}
                  </p>
                  {!pack && <ul className="small" style={{ margin: 0, paddingLeft: '1.1em' }}>{review.assumptions.map((t) => <li key={t}>{t}</li>)}</ul>}
                </section>
              </Fragment>
            );
          })}
          {pack && (
            <section className={`${d.section} ${d.pageBreak}`}>
              <h2>Assumptions and limits</h2>
              <ul className="small" style={{ margin: 0, paddingLeft: '1.1em' }}>{review.assumptions.map((t) => <li key={t}>{t}</li>)}</ul>
              <p className={d.foot}>Worked out by fixed rules from this company&apos;s ledger, invoices, bills, team and the boards people filled in. Nothing is looked up outside and no AI is used.</p>
            </section>
          )}
        </article>
      )}
    </div>
  );
}
