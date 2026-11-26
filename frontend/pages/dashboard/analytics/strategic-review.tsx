import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AddToPlan, { PlanItem } from '@/components/AddToPlan';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import d from '@/styles/strategicReview.module.css';

// Strategic Review (migration 977e/g): the whole-company review strategy firms deliver as a board document, built from
// this company's own books and its consulting-toolkit boards (49 frameworks) by fixed rules (analytics.toolkit_report).
// Shape: governing thought, SCQA, sized recommendations ranked by value, impact/effort, 90-day plan, scorecard, risks,
// one finding per framework, data confidence and every assumption written down. No AI, no outside data.
// (The Cash and profit diagnostic at /dashboard/analytics/diagnostic is a different, cash-focused report.)

type Rec = {
  key: string; rank: number; title: string; why: string; profit: number; cash: number; funding?: number; urgent?: boolean; quick_win: boolean;
  effort: 1 | 2 | 3; weeks: number; confidence: 'high' | 'medium' | 'low'; horizon: string; owner: string; steps: string[];
  kpi: string; target: string; frameworks: string[]; assumption: string;
  report?: PlanItem['report']; fkey?: string; link?: string; source?: string;
};
type Finding = { key: string; family: 'strategy' | 'problem' | 'operations' | 'finance' | 'customers' | 'people'; name: string; headline: string; items: number; source: 'board' | 'books' | 'mixed' | 'none'; points: { title: string; note?: string }[] };
type Report = {
  company: string; base: string; as_of: string; governing_thought: string; saved_at?: string; built_at?: string; cached?: boolean;
  scqa: { situation: string; complication: string; question: string; answer: string };
  headline_numbers: { sales_12m: number; profit_12m: number; customers: number; margin_pct: number | null; cash: number | null; runway_months: number | null; profit_upside: number; cash_upside: number; funding_need?: number };
  recommendations: Rec[]; findings: Finding[];
  risks: { risk: string; detail?: string; likelihood: string; impact: string; mitigation: string }[];
  kpis: { view: string; name: string; value: number; unit: string; line: number | null; status: 'good' | 'act' | 'info' }[];
  assumptions: string[];
  confidence: { months_of_books: number; invoices_12m: number; frameworks_filled: number; frameworks_total: number; needs_input: string[]; lines_linked_pct: number | null };
};

const EFFORT = { 1: 'Low effort', 2: 'Medium effort', 3: 'High effort' } as const;
const FAMILY = { strategy: 'Strategy', finance: 'Money and unit economics', customers: 'Customers', operations: 'Operations and transformation', problem: 'Problem solving', people: 'People, change and risk' } as const;
const SRC = { board: 'Your board', books: 'From the books', mixed: 'Board and books', none: '' } as const;
const valueOf = (x: Rec) => x.profit + Math.max(x.cash, 0) * 0.25;
type Saved = { id: string; taken_at: string; by: string | null; headline_numbers: Report['headline_numbers']; governing_thought: string; recommendations: number };

// How each of the review's own moves is measured once it is in the 90-day plan (the plan reads these from the books)
const MEASURE: Record<string, Pick<PlanItem, 'metric' | 'direction' | 'target'>> = {
  collect: { metric: 'ar_overdue', direction: 'down', target: 0 },
  dso: { metric: 'dso_days', direction: 'down', target: 30 },
  price: { metric: 'net_margin_pct', direction: 'up' },
  cost: { metric: 'expenses_30d', direction: 'down' },
  concentration: { metric: 'top_customer_share_pct', direction: 'down', target: 25 },
  payables: { metric: 'ap_overdue', direction: 'down', target: 0 }
};
const planItem = (x: Rec): PlanItem => ({
  report: x.report || 'strategic_review', fkey: x.fkey || x.key, title: x.title, why: x.why, steps: x.steps,
  impact: x.funding ? null : (x.profit || Math.max(x.cash, 0) || null), link: x.link || '/dashboard/analytics/strategic-review',
  days: Math.min(90, Math.max(14, x.weeks * 7)), ...(x.report ? {} : MEASURE[x.key])
});
const day = (iso: string) => new Date(iso).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });

export default function StrategicReviewPage() {
  return <AppShell><StrategicReview /></AppShell>;
}

function StrategicReview() {
  const account = useAccount();
  const [r, setR] = useState<Report | null>(null);
  const [error, setError] = useState('');
  const [denied, setDenied] = useState(false);
  const [history, setHistory] = useState<Saved[]>([]);
  const [saving, setSaving] = useState(false);
  const loadHistory = useCallback(() => rpc<Saved[]>('analytics', 'strategic_review_history').then((x) => { setHistory(x || []); return x || []; }).catch(() => [] as Saved[]), []);
  // the review is cached for 12 hours and cleared whenever a board changes; Rebuild asks for a fresh one
  const load = useCallback((fresh = false) => rpc<Report>('analytics', 'toolkit_report_cached', { p_refresh: fresh }).then(async (x) => {
    setR(x); setError('');
    // keep a copy each month so the next review can say what changed
    const past = await loadHistory();
    if (!past.length || Date.now() - new Date(past[0].taken_at).getTime() > 25 * 86400000) {
      rpc('analytics', 'strategic_review_save').then(loadHistory).catch(() => undefined);
    }
  }).catch((err) => {
    if (/books|owner, admins/i.test(err.message || '')) setDenied(true); else setError(err.message);
  }), [loadHistory]);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);
  const rebuild = () => { setR(null); load(true); };
  const save = () => { setSaving(true); rpc('analytics', 'strategic_review_save').then(loadHistory).finally(() => setSaving(false)); };
  const openSaved = (id: string) => {
    if (!id) { setR(null); load(); return; }
    rpc<Report>('analytics', 'strategic_review_snapshot', { p_id: id }).then((x) => { setR(x); window.scrollTo(0, 0); }).catch((err) => setError(err.message));
  };

  if (denied) {
    return (
      <div className="stack">
        <AnalyticsNav />
        <div className="page-head"><div><h1>Strategic Review</h1>
          <p className="muted">This review is built from the company&apos;s books, so the owner, admins and accountants can open it.</p></div></div>
        <div className="card stack">
          <p>You can still work on the people-and-process boards your team uses: RACI, SIPOC, DMAIC, DMADV, root cause analysis, STAR, decision trees and more.</p>
          <div><Link className="btn" href="/dashboard/analytics/toolkit?f=raci">Open the team boards</Link></div>
        </div>
      </div>
    );
  }

  const base = r?.base || 'USD';
  const m = (v: number | null | undefined) => (v === null || v === undefined ? '—' : money(v, base));
  const h = r?.headline_numbers;
  const recs = r?.recommendations || [];
  const quick = recs.filter((x) => x.effort === 1 && !x.funding);
  const bucket = (x: Rec) => (x.weeks <= 4 ? 0 : x.weeks <= 8 ? 1 : 2);
  const sized = recs.filter((x) => !x.funding).map(valueOf).sort((a, b) => a - b);
  const median = sized.length ? sized[Math.floor(sized.length / 2)] : 0;
  const high = (x: Rec) => !!x.funding || valueOf(x) >= median;
  // compare with the latest saved review taken on an earlier day than the one on screen
  const shownAt = r?.saved_at || new Date().toISOString();
  const prev = history.find((x) => new Date(x.taken_at).toDateString() !== new Date(shownAt).toDateString() && new Date(x.taken_at) < new Date(shownAt))?.headline_numbers;
  const was = (v: number | null | undefined, kind: 'money' | 'n' = 'money') => (prev && v !== null && v !== undefined
    ? <small className={d.was}>was {kind === 'money' ? m(v) : v}</small> : null);

  return (
    <div className="stack">
      <div className="no-print"><AnalyticsNav /></div>
      {error && <ErrorNotice message={error} onRetry={() => load()} />}
      {!r || !h ? (!error && <div className="card"><p className="muted">Reading your books and every framework board…</p></div>) : (
        <article className={d.doc}>
          <div className={`${d.bar} no-print`}>
            <span style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
              <Link className="btn ghost small" href="/dashboard/analytics/toolkit">Open the toolkit</Link>
              <Link className="btn ghost small" href="/dashboard/analytics/framework-report?f=all">Board pack: every framework report</Link>
            </span>
            <span style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
              {history.length > 0 && (
                <select aria-label="Saved reviews" className={d.pick} value={r.saved_at ? history.find((x) => x.taken_at === r.saved_at)?.id || '' : ''} onChange={(e) => openSaved(e.target.value)}>
                  <option value="">Today&apos;s review</option>
                  {history.map((x) => <option key={x.id} value={x.id}>Saved {day(x.taken_at)}{x.by ? ` by ${x.by}` : ''}</option>)}
                </select>
              )}
              {!r.saved_at && <button type="button" className="btn ghost small" disabled={saving} onClick={save}>{saving ? 'Saving…' : 'Save this review'}</button>}
              <Link className="btn ghost small" href="/dashboard/team" title="Invite your accountant or adviser with the Accountant role: they sign in and see this review and the books, nothing else changes">Share with your adviser</Link>
              <button type="button" className="btn ghost small" onClick={rebuild}>Rebuild from today&apos;s books</button>
              <button type="button" className="btn small" onClick={() => window.print()}>Print or save as PDF</button>
            </span>
          </div>

          {r.saved_at && (
            <div className={`${d.savedNote} no-print`} role="status">
              <span>You are reading the review saved on {day(r.saved_at)}. Numbers are as they were then.</span>
              <button type="button" className="btn small" onClick={() => openSaved('')}>Back to today</button>
            </div>
          )}
          <header className={d.cover}>
            <p className={d.eyebrow}>Strategic Review · {r.company}</p>
            <h1>What to do in the next 90 days</h1>
            <p className={d.coverMeta}>As of {new Date(r.as_of).toLocaleDateString(undefined, { day: 'numeric', month: 'long', year: 'numeric' })}{r.built_at && !r.saved_at ? ` · worked out at ${new Date(r.built_at).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' })}` : ''} · built from your books and {r.confidence.frameworks_total} consulting frameworks · figures in {base}</p>
            <p className={d.answer}>{r.governing_thought}</p>
          </header>

          <section className={d.section} aria-labelledby="s1">
            <h2 id="s1"><span className={d.num}>01</span> Executive summary</h2>
            <div className={d.stats}>
              <div className={d.stat}><span>Sales, last 12 months</span><b>{m(h.sales_12m)}</b>{was(prev?.sales_12m)}</div>
              <div className={`${d.stat} ${h.profit_12m < 0 ? d.bad : d.good}`}><span>{h.profit_12m < 0 ? 'Loss' : 'Profit'}, last 12 months</span><b>{m(Math.abs(h.profit_12m))}</b>{prev && <small className={d.was}>was {prev.profit_12m < 0 ? 'a loss of ' : ''}{m(Math.abs(prev.profit_12m))}</small>}</div>
              <div className={`${d.stat} ${(h.runway_months ?? 99) < 6 ? d.bad : ''}`}><span>Months of cash</span><b>{h.runway_months ?? '—'}</b>{was(prev?.runway_months, 'n')}</div>
              <div className={`${d.stat} ${d.good}`}><span>Profit upside a year</span><b>{m(h.profit_upside)}</b>{was(prev?.profit_upside)}</div>
              <div className={`${d.stat} ${d.good}`}><span>Cash that can be freed</span><b>{m(h.cash_upside)}</b>{was(prev?.cash_upside)}</div>
              {!!h.funding_need && <div className={`${d.stat} ${d.bad}`}><span>Funding to reach 6 months</span><b>{m(h.funding_need)}</b></div>}
            </div>
            <div className={d.scqa}>
              <div><h3>Situation</h3><p>{r.scqa.situation}</p></div>
              <div><h3>Complication</h3><p>{r.scqa.complication}</p></div>
              <div><h3>Question</h3><p>{r.scqa.question}</p></div>
              <div><h3>Answer</h3><p>{r.scqa.answer}</p></div>
            </div>
          </section>

          <section className={d.section} aria-labelledby="s2">
            <h2 id="s2"><span className={d.num}>02</span> Recommendations, ranked by value</h2>
            <p className={d.lead}>Each move shows the evidence, its size, who owns it, the first three steps and how you will know it worked. Value = profit a year plus a quarter of one-off cash freed; anything urgent comes first.</p>
            {recs.length === 0 ? <p className="muted">No move stands out from the books yet. Add a full year of sales and fill the boards marked &ldquo;needs your input&rdquo;.</p> : (
              <div className={d.recs}>
                {recs.map((x) => (
                  <div key={x.key} className={`${d.rec} ${x.urgent ? d.urgent : ''}`}>
                    <span className={d.rank}>{x.rank}</span>
                    <div><p className={d.recTitle}>{x.title}</p><p className={d.recWhy}>{x.why}</p></div>
                    <div className={d.money}>
                      {x.funding ? <><b>{m(x.funding)}</b><small>to raise</small></>
                        : x.profit > 0 ? <><b>+{m(x.profit)}</b><small>profit a year</small></>
                          : <><b>{x.cash >= 0 ? '+' : ''}{m(x.cash)}</b><small>cash, one-off</small></>}
                    </div>
                    <div className={d.tags}>
                      {x.urgent && <span className={`${d.tag} ${d.hot}`}>Urgent</span>}
                      {x.quick_win && <span className={`${d.tag} ${d.win}`}>Quick win</span>}
                      <span className={d.tag}>{EFFORT[x.effort]}</span>
                      <span className={d.tag}>Impact in ~{x.weeks} weeks</span>
                      <span className={d.tag}>{x.confidence[0].toUpperCase() + x.confidence.slice(1)} confidence</span>
                      <span className={d.tag}>Owner: {x.owner}</span>
                      {x.source && x.link && <Link className={`${d.tag} ${d.fromTag}`} href={x.link}>From {x.source}</Link>}
                      {!r.saved_at && <span className={d.planBtn}><AddToPlan item={planItem(x)} /></span>}
                    </div>
                    <div className={d.recBody}>
                      <div><h4>First steps</h4><ol>{x.steps.map((s) => <li key={s}>{s}</li>)}</ol></div>
                      <div><h4>Measure</h4><p style={{ margin: 0 }}>{x.kpi}: <b>{x.target}</b></p>
                        <h4 style={{ marginTop: 8 }}>Frameworks behind it</h4><p style={{ margin: 0 }}>{x.frameworks.join(', ')}</p></div>
                      <div><h4>Assumption</h4><p style={{ margin: 0 }} className="muted">{x.assumption}</p></div>
                    </div>
                  </div>
                ))}
              </div>
            )}
          </section>

          {recs.length > 0 && (
            <section className={d.section} aria-labelledby="s3">
              <h2 id="s3"><span className={d.num}>03</span> Impact and effort</h2>
              <div className={d.matrix}>
                {([['High impact, low effort', true, true], ['High impact, more effort', true, false], ['Lower impact, low effort', false, true], ['Lower impact, more effort', false, false]] as const).map(([label, hi, easy]) => {
                  const here = recs.filter((x) => high(x) === hi && (x.effort === 1) === easy);
                  return (
                    <div key={label} className={`${d.cell} ${hi && easy ? d.win : ''}`}>
                      <h3>{label}{hi && easy ? ' · do first' : ''}</h3>
                      {here.length === 0 ? <span className="muted small">—</span> : here.map((x) => <span key={x.key} className={d.chip}>{x.rank}. {x.title}</span>)}
                    </div>
                  );
                })}
              </div>
              <p className={d.axisNote}>{quick.length} quick win{quick.length === 1 ? '' : 's'}: low effort, money in within weeks.</p>
            </section>
          )}

          {recs.length > 0 && (
            <section className={d.section} aria-labelledby="s4">
              <h2 id="s4"><span className={d.num}>04</span> 90-day plan</h2>
              <div className={d.road}>
                {['Days 1–30', 'Days 31–60', 'Days 61–90'].map((label, i) => {
                  const here = recs.filter((x) => bucket(x) === i);
                  return (
                    <div key={label} className={d.phase}>
                      <h3>{label}</h3>
                      {here.length === 0 ? <span className="muted small">Carry on with the moves started earlier.</span>
                        : <ul>{here.map((x) => <li key={x.key}><b>{x.title}</b>: {x.steps[0]} <span className="muted">({x.owner})</span></li>)}</ul>}
                    </div>
                  );
                })}
              </div>
            </section>
          )}

          <section className={d.section} aria-labelledby="s5">
            <h2 id="s5"><span className={d.num}>05</span> Scorecard</h2>
            <div className="table-wrap"><table>
              <thead><tr><th>View</th><th>Measure</th><th className="num">Now</th><th className="num">Line</th><th>Status</th></tr></thead>
              <tbody>{r.kpis.map((k) => (
                <tr key={k.name}><td>{k.view}</td><td>{k.name}</td>
                  <td className="num">{k.unit === base ? m(k.value) : `${k.value}${k.unit === '%' ? '%' : ` ${k.unit}`}`}</td>
                  <td className="num">{k.line === null ? '—' : k.unit === '%' ? `${k.line}%` : k.unit === base ? m(k.line) : `${k.line} ${k.unit}`}</td>
                  <td><span className={`${d.status} ${d[k.status]}`}>{k.status === 'good' ? 'On track' : k.status === 'act' ? 'Act' : 'Watch'}</span></td></tr>
              ))}</tbody>
            </table></div>
          </section>

          <section className={d.section} aria-labelledby="s6">
            <h2 id="s6"><span className={d.num}>06</span> Risks and what to do about them</h2>
            {r.risks.length === 0 ? <p className="muted">No major risk shows in the books or on the SWOT board.</p> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Risk</th><th>Likelihood</th><th>Impact</th><th>Mitigation</th></tr></thead>
                <tbody>{r.risks.map((x) => (
                  <tr key={x.risk}><td className="wrap"><b>{x.risk}</b>{x.detail && <div className="small muted">{x.detail}</div>}</td>
                    <td>{x.likelihood}</td><td>{x.impact}</td><td className="wrap small">{x.mitigation}</td></tr>
                ))}</tbody>
              </table></div>
            )}
          </section>

          <section className={d.section} aria-labelledby="s7">
            <h2 id="s7"><span className={d.num}>07</span> What each framework says</h2>
            <p className={d.lead}>{r.confidence.frameworks_filled} of {r.confidence.frameworks_total} frameworks have content. Your own boards are used first; where a board is empty, the suggestions from the books stand in.</p>
            <div className={d.families}>
              {(Object.keys(FAMILY) as (keyof typeof FAMILY)[]).filter((fam) => r.findings.some((x) => x.family === fam)).map((fam) => (
                <div key={fam} className={d.family}>
                  <h3>{FAMILY[fam]}</h3>
                  <div className={d.cards}>
                    {r.findings.filter((x) => x.family === fam).map((x) => (
                      <Link key={x.key} href={`/dashboard/analytics/framework-report?f=${x.key}`} className={`${d.card} ${x.source === 'none' ? d.empty : ''}`} style={{ color: 'inherit', textDecoration: 'none' }}>
                        <span className={d.cardHead}><b>{x.name}</b>{x.source !== 'none' && <span className={d.src}>{SRC[x.source]}</span>}</span>
                        <p className={d.headline}>{x.headline}</p>
                        {x.points.length > 0 && <ul className={d.points}>{x.points.slice(0, 3).map((p, i) => <li key={i}>{p.title}</li>)}</ul>}
                      </Link>
                    ))}
                  </div>
                </div>
              ))}
            </div>
          </section>

          <section className={d.section} aria-labelledby="s8">
            <h2 id="s8"><span className={d.num}>08</span> How sure we are</h2>
            <div className={d.stats}>
              <div className={d.stat}><span>Months of books</span><b>{r.confidence.months_of_books}</b></div>
              <div className={d.stat}><span>Invoices, last 12 months</span><b>{r.confidence.invoices_12m}</b></div>
              <div className={d.stat}><span>Frameworks with content</span><b>{r.confidence.frameworks_filled}/{r.confidence.frameworks_total}</b></div>
              {r.confidence.lines_linked_pct !== null && <div className={d.stat}><span>Sales lines linked to products</span><b>{r.confidence.lines_linked_pct}%</b></div>}
            </div>
            {r.confidence.needs_input.length > 0 && <p className="small">Needs your input: {r.confidence.needs_input.join(', ')}.</p>}
            <ul className="small" style={{ margin: 0, paddingLeft: '1.1em' }}>{r.assumptions.map((a) => <li key={a}>{a}</li>)}</ul>
            <p className={d.foot}>Worked out by fixed rules from this company&apos;s ledger, invoices, bills, team and the boards people filled in. Nothing is looked up outside and no AI is used. Values are estimates for ranking and planning, not audited forecasts.</p>
          </section>
        </article>
      )}
    </div>
  );
}
