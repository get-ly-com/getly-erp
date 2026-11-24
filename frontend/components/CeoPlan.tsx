import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import c from '@/styles/ceo.module.css';

// 90-day CEO plan (migration 937): ranked actions written by rules from alerts, book checks, the cash forecast and
// opportunities, each with an owner, a due date and a target that is measured from the books every time it opens.

type Item = {
  id: string; key: string; source: 'alert' | 'books' | 'cash' | 'opportunity' | 'ops' | 'report'; title: string; why: string | null; steps: string[];
  metric: string | null; direction: 'up' | 'down' | null; baseline: number | null; target: number | null; impact: number | null;
  priority: number; due_on: string | null; owner: string | null; owner_email: string | null; suggested_owner?: string | null; suggested_email?: string | null;
  status: 'open' | 'in_progress' | 'done' | 'dropped'; auto_closed: boolean; link: string | null; done_at: string | null;
  current: number | null; progress: number | null; met: boolean;
  stages?: { n: number; label: string; target: number; by: string; met: boolean }[];
};
type Plan = { can_act: boolean; base: string; built_at: string | null; members: { id: string; email: string }[]; items: Item[] };

const STATUS: Record<Item['status'], string> = { open: 'Not started', in_progress: 'In progress', done: 'Done', dropped: 'Dropped' };
const SOURCE: Record<Item['source'], string> = { alert: 'Number off target', books: 'Books', cash: 'Cash', opportunity: 'Opportunity', ops: 'Operations', report: 'From a report' };
// Which actions belong to the CFO's and the COO's part of the plan
const FIN_METRICS = ['cash_runway_months', 'net_margin_pct', 'ar_overdue_pct', 'dso_days', 'cash_balance', 'monthly_burn', 'ap_overdue'];
const inScope = (it: Item, scope: 'all' | 'finance' | 'ops') => scope === 'all' ? true
  : scope === 'ops' ? it.source === 'ops'
    : it.source === 'books' || it.source === 'cash' || (it.source === 'alert' && FIN_METRICS.includes(it.metric || ''));
const shortDate = (d: string) => new Date(`${d}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
const fmtVal = (metric: string | null, v: number | null) => {
  if (v === null || v === undefined) return '—';
  if (!metric) return String(v);
  if (metric.startsWith('book:')) return Number(v) >= 1 ? 'Fixed' : 'Not fixed';
  if (metric.endsWith('_pct')) return `${v}%`;
  if (metric === 'dso_days') return `${v} days`;
  if (metric === 'cash_runway_months') return `${v} months`;
  return Number(v).toLocaleString();
};

export default function CeoPlan({ scope = 'all', title = '90-day plan' }: { scope?: 'all' | 'finance' | 'ops'; title?: string }) {
  const [plan, setPlan] = useState<Plan | null>(null);
  const [open, setOpen] = useState<string | null>(null);
  const [showDone, setShowDone] = useState(false);
  const busy = useSubmit();
  const load = useCallback(async () => { try { setPlan(await rpc<Plan>('analytics', 'ceo_plan')); } catch { setPlan(null); } }, []);
  useEffect(() => { load(); }, [load]);

  const update = (it: Item, patch: Record<string, unknown>, done: string) => busy.run(async () => {
    try { await rpc('analytics', 'ceo_plan_update', { p_id: it.id, p_patch: patch }); toast.success(done); await load(); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const assignAll = () => busy.run(async () => {
    try { const r = await rpc<{ assigned: number }>('analytics', 'ceo_plan_assign_suggested'); toast.success(`${r.assigned} action${r.assigned === 1 ? '' : 's'} given an owner`); await load(); }
    catch (err: any) { toast.error('Not assigned', { detail: err.message }); }
  });
  const rebuild = () => busy.run(async () => {
    try { const r = await rpc<{ open: number }>('analytics', 'ceo_plan_build'); toast.success(`Plan rebuilt: ${r.open} open actions`); await load(); }
    catch (err: any) { toast.error('Not rebuilt', { detail: err.message }); }
  });

  if (!plan) return null;
  const items = plan.items.filter((x) => inScope(x, scope));
  const live = items.filter((x) => x.status === 'open' || x.status === 'in_progress');
  const closed = items.filter((x) => x.status === 'done' || x.status === 'dropped');
  const atStake = live.reduce((s, x) => s + Number(x.impact || 0), 0);
  const metCount = live.filter((x) => x.met).length;
  const today = new Date().toISOString().slice(0, 10);

  return (
    <section className="card" aria-label={title}>
      <div className={c.sectionHead}>
        <h2>{title}: {live.length} action{live.length === 1 ? '' : 's'}</h2>
        <span style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
          <span className="muted small">{atStake > 0 ? `${money(atStake, plan.base)} at stake` : ''}{metCount ? ` · ${metCount} target${metCount === 1 ? '' : 's'} already met` : ''}</span>
          {plan.can_act && live.some((x) => !x.owner && x.suggested_owner) && (
            <button type="button" className="btn ghost small" disabled={busy.busy} onClick={assignAll}>Give owners to {live.filter((x) => !x.owner && x.suggested_owner).length} actions</button>
          )}
          {plan.can_act && <button type="button" className="btn ghost small" disabled={busy.busy} onClick={rebuild}>Rebuild</button>}
        </span>
      </div>
      <p className="muted small" style={{ margin: '4px 0 10px' }}>Written by rules from your books, ranked by urgency and money. Progress is measured from the books each time you open this; actions close themselves when their cause is gone.</p>
      {live.length === 0 ? <p className="muted">Nothing needs action right now.</p> : (
        <ol className={c.opps}>
          {live.map((it, i) => {
            const overdue = it.due_on && it.due_on < today;
            return (
              <li key={it.id} className={c.opp}>
                <span className={c.rank}>{i + 1}</span>
                <div>
                  <p className={c.oppTitle}>{it.title}{it.met && <span className={c.recommended} style={{ marginLeft: 6 }}>Target met</span>}</p>
                  {it.why && <p className={c.oppText}>{it.why}</p>}
                  {it.metric && it.target !== null && (
                    <div style={{ marginTop: 6 }} aria-label={`Progress ${it.progress ?? 0}%`}>
                      <div style={{ height: 6, borderRadius: 3, background: 'var(--sunken)', overflow: 'hidden' }}>
                        <div style={{ width: `${it.progress ?? 0}%`, height: '100%', background: it.met ? 'var(--good)' : 'var(--accent)' }} />
                      </div>
                      <p className={c.oppMeta}>Now {fmtVal(it.metric, it.current)} · started at {fmtVal(it.metric, it.baseline)} · target {fmtVal(it.metric, it.target)}</p>
                    </div>
                  )}
                  {it.stages && it.stages.length > 0 && (() => {
                    const next = it.stages.find((s) => !s.met);
                    return (
                      <div style={{ marginTop: 6 }}>
                        {next && <p className={c.oppMeta} style={{ marginTop: 0 }}><strong>Next step {next.n} of {it.stages.length}:</strong> {next.label}, {fmtVal(it.metric, next.target)} by {shortDate(next.by)}</p>}
                        <ol aria-label={`Steps for ${it.title}`} style={{ display: 'flex', flexWrap: 'wrap', gap: 6, listStyle: 'none', padding: 0, margin: '4px 0 0' }}>
                          {it.stages.map((s) => (
                            <li key={s.n} className={`badge ${s.met ? 'done' : ''}`} style={{ fontWeight: next && next.n === s.n ? 600 : 400 }}>
                              {s.met ? 'Done: ' : `${s.n}. `}{s.label} · {fmtVal(it.metric, s.target)} · {shortDate(s.by)}
                            </li>
                          ))}
                        </ol>
                      </div>
                    );
                  })()}
                  <p className={c.oppMeta}>
                    {SOURCE[it.source]} · due {it.due_on ? new Date(it.due_on).toLocaleDateString(undefined, { day: 'numeric', month: 'short' }) : '—'}
                    {overdue ? ' (overdue)' : ''}{it.owner_email ? ` · ${it.owner_email}` : it.suggested_email ? ` · no owner yet (suggested: ${it.suggested_email})` : ' · no owner yet'}
                    {it.steps.length > 0 && <> · <button type="button" className="link" onClick={() => setOpen(open === it.id ? null : it.id)}>{open === it.id ? 'Hide steps' : 'First steps'}</button></>}
                  </p>
                  {open === it.id && <ol className={c.steps}>{it.steps.map((s) => <li key={s}>{s}</li>)}</ol>}
                </div>
                <div className={c.money}>{Number(it.impact) > 0 ? <><strong>{money(it.impact, plan.base)}</strong><span>at stake</span></> : null}</div>
                <div className={c.oppActions}>
                  {plan.can_act ? (
                    <>
                      <select aria-label={`Status of ${it.title}`} value={it.status} disabled={busy.busy} onChange={(e) => update(it, { status: e.target.value }, 'Status saved')}>
                        {(Object.keys(STATUS) as Item['status'][]).map((k) => <option key={k} value={k}>{STATUS[k]}</option>)}
                      </select>
                      <select aria-label={`Owner of ${it.title}`} value={it.owner || ''} disabled={busy.busy} onChange={(e) => update(it, { owner: e.target.value }, 'Owner saved')}>
                        <option value="">No owner</option>
                        {plan.members.map((m) => <option key={m.id} value={m.id}>{m.email}</option>)}
                      </select>
                      <input type="date" aria-label={`Due date of ${it.title}`} value={it.due_on || ''} disabled={busy.busy} style={{ width: 'auto' }}
                        onChange={(e) => update(it, { due_on: e.target.value }, 'Due date saved')} />
                    </>
                  ) : <span className="badge">{STATUS[it.status]}</span>}
                  {it.link && <Link className="btn ghost small" href={it.link}>Work on it</Link>}
                </div>
              </li>
            );
          })}
        </ol>
      )}
      {closed.length > 0 && (
        <p className="muted small" style={{ marginTop: 8 }}>
          <button type="button" className="link" onClick={() => setShowDone(!showDone)}>{showDone ? 'Hide' : 'Show'} {closed.length} closed in the last 30 days</button>
        </p>
      )}
      {showDone && (
        <ul className={c.history}>
          {closed.map((it) => <li key={it.id}><span className="badge done">{it.auto_closed ? 'Closed by the books' : STATUS[it.status]}</span> {it.title}</li>)}
        </ul>
      )}
    </section>
  );
}
