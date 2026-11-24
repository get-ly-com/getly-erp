import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AnalyticsNav, { Attention } from '@/components/AnalyticsNav';
import Segmented from '@/components/ui/Segmented';
import a from '@/styles/analytics.module.css';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Stat, StatusPill } from '@/components/PlanningKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { NOTE_STATUS, Overview, Variance, VarianceRow, money, monthLabel, pct } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/planning.module.css';

// Actual against plan, by account or cost centre, from the general ledger. Each line can carry
// comments with an owner and a status, so a variance gets explained once and followed up.

export default function VariancePage() {
  return <AppShell><VarianceApp /></AppShell>;
}

const NO_CC = 'No cost centre';

function VarianceApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [meta, setMeta] = useState<Overview | null>(null);
  const [version, setVersion] = useState('');
  const [from, setFrom] = useState('');
  const [to, setTo] = useState('');
  const [by, setBy] = useState<'account' | 'cost_center'>('account');
  const [data, setData] = useState<Variance | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<VarianceRow | null>(null);
  const [note, setNote] = useState({ comment: '', owner_id: '', status: 'open', due_date: '' });
  const saving = useSubmit();
  const [loading, setLoading] = useState(false);
  const [query, setQuery] = useState('');
  const [view, setView] = useState<'all' | 'worse' | 'open'>('all');

  useEffect(() => {
    if (!account?.tenantId) return;
    rpc<Overview>('planning', 'overview').then((o) => {
      setMeta(o);
      const wanted = typeof router.query.v === 'string' ? router.query.v : '';
      const pick = o.versions.find((v) => v.id === wanted)
        || o.versions.find((v) => v.kind === 'budget' && (v.status === 'approved' || v.status === 'locked'))
        || o.versions[0];
      setVersion(pick?.id || '');
    }).catch((err) => setError(err.message));
  }, [account?.tenantId, router.query.v]);

  const load = useCallback(async () => {
    if (!version) return;
    setLoading(true);
    try {
      const v = await rpc<Variance>('planning', 'variance', { p_version: version, p_from: from ? `${from}-01` : null, p_to: to ? `${to}-01` : null, p_by: by });
      setData(v); setError('');
      if (!from) setFrom(v.from.slice(0, 7));
      if (!to) setTo(v.to.slice(0, 7));
      setOpen((now) => (now ? v.rows.find((r) => r.account_id === now.account_id && r.cost_center_id === now.cost_center_id) || null : null));
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  }, [version, from, to, by]);
  useEffect(() => { load(); }, [load]);

  const base = data?.base || meta?.base || 'USD';
  const t = data?.totals;
  const profitPlan = t ? Number(t.revenue_plan) - Number(t.costs_plan) : 0;
  const profitActual = t ? Number(t.revenue_actual) - Number(t.costs_actual) : 0;
  const biggest = useMemo(() => Math.max(1, ...(data?.rows || []).map((r) => Math.abs(Number(r.variance)))), [data]);
  const current = meta?.versions.find((v) => v.id === version);

  // Lines worse than plan, and lines nobody has explained yet: the two things to chase
  const allRows = data?.rows || [];
  const isWorse = (r: VarianceRow) => !r.favourable && Number(r.variance) !== 0;
  const isOpen = (r: VarianceRow) => isWorse(r) && !r.notes.some((n) => n.status === 'explained');
  const counts = { all: allRows.length, worse: allRows.filter(isWorse).length, open: allRows.filter(isOpen).length };
  const needle = query.trim().toLowerCase();
  const rows = allRows.filter((r) => (view === 'all' || (view === 'worse' ? isWorse(r) : isOpen(r)))
    && (!needle || `${r.code} ${r.name} ${r.cost_center || ''}`.toLowerCase().includes(needle)));
  const chase = allRows.filter(isOpen).sort((x, y) => Math.abs(Number(y.variance)) - Math.abs(Number(x.variance))).slice(0, 3);
  const filtered = view !== 'all' || !!needle;

  const addNote = (event: FormEvent) => {
    event.preventDefault();
    if (!open || !data) return;
    saving.run(async () => {
      try {
        await rpc('planning', 'save_variance_note', {
          p_note: null,
          p_data: { version_id: data.version.id, account_id: open.account_id, cost_center_id: by === 'cost_center' ? open.cost_center_id : null, ...note, owner_id: note.owner_id || null, due_date: note.due_date || null }
        });
        toast.success('Comment added');
        setNote({ comment: '', owner_id: '', status: 'open', due_date: '' });
        await load();
      } catch (err: any) { toast.error('The comment wasn’t saved', { detail: err.message }); }
    });
  };

  const setStatus = (id: string, n: VarianceRow['notes'][number], status: string) => saving.run(async () => {
    try {
      await rpc('planning', 'save_variance_note', { p_note: id, p_data: { comment: n.comment, owner_id: n.owner_id, status, due_date: n.due_date } });
      await load();
    } catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });

  if (meta && meta.versions.length === 0) {
    return (
      <div className="stack">
        <AnalyticsNav />
        <div className="page-head"><div><h1>Variance</h1><p className="muted">Actual against plan, line by line.</p></div></div>
        <div className="card"><EmptyState icon="analytics" title="Make a plan first" line="Variance compares the ledger with a budget or forecast." action={{ label: 'Go to plans', href: '/dashboard/analytics/plans' }} /></div>
      </div>
    );
  }

  return (
    <div className={`stack ${a.touch}`}>
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Variance</h1>
          {t ? (
            <p className={a.headline}>
              <span>Profit against plan</span>
              <strong>{money(profitActual - profitPlan, base)} <span className={a.word}>{profitActual >= profitPlan ? 'ahead of plan' : 'behind plan'}</span></strong>
              <span>{money(profitActual, base)} actual, {money(profitPlan, base)} planned</span>
            </p>
          ) : <p className="muted">Actual from your books against the plan, with the reasons written down.</p>}
        </div>
      </div>

      <div className="report-filters">
        <label>Plan
          <select value={version} onChange={(e) => { setVersion(e.target.value); setFrom(''); setTo(''); }}>
            {meta?.versions.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
          </select>
        </label>
        <label>From<input type="month" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
        <label>To<input type="month" value={to} onChange={(e) => setTo(e.target.value)} /></label>
        <Segmented label="Group by" value={by} onChange={setBy}
          options={[{ value: 'account', label: 'By account' }, { value: 'cost_center', label: 'By cost centre' }]} />
      </div>
      {current && <p className="muted small" style={{ margin: 0 }}>{current.name} <StatusPill status={current.status} /> · <Link href={`/dashboard/analytics/plans/${current.id}`}>Open the plan</Link>{data && <> · {monthLabel(data.from)} to {monthLabel(data.to)}</>}</p>}

      <ErrorNotice title="Variance didn’t load" message={error} onRetry={load} />
      {!data && !error && <div aria-busy="true" aria-label="Loading variance"><SkeletonStats count={3} /><SkeletonTable rows={6} columns={6} /></div>}
      <p className="sr-only" role="status" aria-live="polite">{loading ? 'Loading…' : data ? `${counts.all} lines, ${counts.worse} worse than plan, ${counts.open} not yet explained.` : ''}</p>
      {loading && data && <p className={a.busy} aria-hidden="true">Updating…</p>}

      {data && t && (
        <>
          <Attention title="Worse than plan and not explained" clear="Every line worse than plan has an explanation."
            items={chase.map((r) => ({
              key: `${r.account_id}-${r.cost_center_id}`, tone: 'danger', flag: r.type === 'revenue' ? 'Sales short' : 'Over budget',
              text: <>{r.code} {r.name}{r.cost_center ? ` · ${r.cost_center}` : ''}: <b className="tabular">{money(r.variance, base)}</b> ({pct(r.variance_pct)})</>,
              action: <button type="button" className="link" onClick={() => setOpen(r)}>Explain</button>
            }))} />
          <div className="stats">
            <Stat label="Sales against plan" value={money(Number(t.revenue_actual) - Number(t.revenue_plan), base)}
              tone={Number(t.revenue_actual) >= Number(t.revenue_plan) ? 'good' : 'bad'}
              note={`${money(t.revenue_actual, base)} actual, ${money(t.revenue_plan, base)} planned`} />
            <Stat label="Costs against plan" value={money(Number(t.costs_actual) - Number(t.costs_plan), base)}
              tone={Number(t.costs_actual) <= Number(t.costs_plan) ? 'good' : 'bad'}
              note={`${money(t.costs_actual, base)} actual, ${money(t.costs_plan, base)} planned`} />
            <Stat label="Profit against plan" value={money(profitActual - profitPlan, base)} tone={profitActual >= profitPlan ? 'good' : 'bad'}
              note={`${money(profitActual, base)} actual, ${money(profitPlan, base)} planned`} />
          </div>

          {data.rows.length > 0 && (
            <div className={a.filters}>
              <input type="search" aria-label="Find an account or cost centre" placeholder="Find an account or cost centre" value={query} onChange={(e) => setQuery(e.target.value)} />
              <Segmented label="Show lines" value={view} onChange={setView} options={[
                { value: 'all', label: `All ${counts.all}` },
                { value: 'worse', label: `Worse than plan ${counts.worse}` },
                { value: 'open', label: `Not explained ${counts.open}` }
              ]} />
            </div>
          )}

          <div className="card table-wrap">
            {data.rows.length === 0 ? <EmptyState compact icon="analytics" title="Nothing to compare in these months" line="Pick months the plan covers." /> : rows.length === 0 ? (
              <EmptyState compact icon="search" title="No lines match" line={view === 'open' && !needle ? 'Every line worse than plan is explained.' : 'Try another word or show every line.'}
                action={filtered ? { label: 'Clear filters', onClick: () => { setQuery(''); setView('all'); } } : undefined} />
            ) : (
              <table>
                <thead>
                  <tr>
                    <th>Account</th>{by === 'cost_center' && <th className={a.hideSm}>Cost centre</th>}
                    <th className={`num ${a.hideSm}`}>Plan</th><th className={`num ${a.hideSm}`}>Actual</th><th className="num">Difference</th><th className={`num ${a.hideSm}`}>%</th>
                    <th className={`${p.barCell} ${a.hideSm}`}><span className="sr-only">Size</span></th><th>Comments</th>
                  </tr>
                </thead>
                <tbody>
                  {rows.map((r) => {
                    const share = Math.min(100, (Math.abs(Number(r.variance)) / biggest) * 100);
                    const openNotes = r.notes.filter((n) => n.status !== 'explained').length;
                    return (
                      <tr key={`${r.account_id}-${r.cost_center_id}`} onClick={() => setOpen(r)} style={{ cursor: 'pointer' }}>
                        <td className="wrap">
                          <button type="button" className={a.rowButton} onClick={(e) => { e.stopPropagation(); setOpen(r); }}>{r.code} {r.name}</button>
                          {' '}<span className="muted small">{r.type === 'revenue' ? 'sales' : 'cost'}</span>
                        </td>
                        {by === 'cost_center' && <td className={a.hideSm}>{r.cost_center || <span className="muted">{NO_CC}</span>}</td>}
                        <td className={`num ${a.hideSm}`}>{money(r.plan, base)}</td>
                        <td className={`num ${a.hideSm}`}>{money(r.actual, base)}</td>
                        <td className={`num ${Number(r.variance) === 0 ? '' : r.favourable ? p.good : p.bad}`}>
                          {money(r.variance, base)}
                          {Number(r.variance) !== 0 && <span className={a.word}>{r.favourable ? 'better' : 'worse'}</span>}
                        </td>
                        <td className={`num ${a.hideSm}`}>{pct(r.variance_pct)}</td>
                        <td className={`${p.barCell} ${a.hideSm}`}><div className={p.vbar} aria-hidden="true"><i className={r.favourable ? p.fav : p.unfav} style={{ left: 0, width: `${share}%` }} /></div></td>
                        <td>
                          {r.notes.length ? <span className={`badge ${openNotes ? 'pending' : 'approved'}`}>{r.notes.length} {r.notes.length === 1 ? 'comment' : 'comments'}</span>
                            : <button className="small ghost" onClick={(e) => { e.stopPropagation(); setOpen(r); }}>Explain</button>}
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            )}
          </div>
          <p className={p.source}>
            Actual is the general ledger: sales are credits less debits on revenue accounts, costs are debits less credits on expense accounts, by entry date.
            Green is good news: sales above plan or costs below it. {by === 'cost_center' && `Ledger lines without a cost centre show as “${NO_CC}”.`}
          </p>
        </>
      )}

      <Drawer open={!!open} title={open ? `${open.code} ${open.name}` : ''} subtitle={open ? `${open.cost_center ? `${open.cost_center} · ` : ''}${money(open.actual, base)} actual against ${money(open.plan, base)} planned` : ''} onClose={() => setOpen(null)}>
        {open && (
          <div className="stack">
            <dl className={p.kv}>
              <div><dt>Difference</dt><dd className={open.favourable ? p.good : p.bad}>{money(open.variance, base)} ({pct(open.variance_pct)})</dd></div>
              <div><dt>What it means</dt><dd style={{ fontWeight: 400 }}>{open.favourable ? 'Better than plan' : 'Worse than plan'}</dd></div>
            </dl>
            <h4 style={{ margin: 0 }}>Comments</h4>
            {open.notes.length === 0 ? <p className="muted small" style={{ margin: 0 }}>No one has explained this yet.</p> : (
              <ul className={p.noteList}>
                {open.notes.map((n) => (
                  <li key={n.id}>
                    <div style={{ whiteSpace: 'pre-wrap' }}>{n.comment}</div>
                    <div className={p.noteMeta}>
                      <span className={`badge ${n.status === 'explained' ? 'approved' : n.status === 'action' ? 'overdue' : 'pending'}`}>{NOTE_STATUS[n.status]}</span>
                      {n.owner && <span>Owner {n.owner}</span>}
                      {n.due_date && <span>Due {new Date(`${n.due_date}T00:00:00`).toLocaleDateString()}</span>}
                      <span>Updated {new Date(n.updated_at).toLocaleDateString()}</span>
                      {canEdit && n.status !== 'explained' && <button className="link small" disabled={saving.busy} onClick={() => setStatus(n.id, n, 'explained')}>{saving.busy ? 'Saving…' : 'Mark explained'}</button>}
                    </div>
                  </li>
                ))}
              </ul>
            )}
            {canEdit && (
              <form onSubmit={addNote} className="stack">
                <label>Add a comment<textarea required maxLength={2000} rows={3} value={note.comment} onChange={(e) => setNote({ ...note, comment: e.target.value })} placeholder="What happened, and what we’ll do about it" /></label>
                <div className="form-grid">
                  <label>Owner
                    <select value={note.owner_id} onChange={(e) => setNote({ ...note, owner_id: e.target.value })}>
                      <option value="">Nobody yet</option>
                      {meta?.members.map((m) => <option key={m.id} value={m.id}>{m.email}</option>)}
                    </select>
                  </label>
                  <label>Status
                    <select value={note.status} onChange={(e) => setNote({ ...note, status: e.target.value })}>
                      {Object.entries(NOTE_STATUS).map(([k, l]) => <option key={k} value={k}>{l}</option>)}
                    </select>
                  </label>
                  <label>Due<input type="date" value={note.due_date} onChange={(e) => setNote({ ...note, due_date: e.target.value })} /></label>
                </div>
                <div className="form-actions"><button className="primary" disabled={saving.busy}>{saving.busy ? 'Adding…' : 'Add comment'}</button></div>
              </form>
            )}
          </div>
        )}
      </Drawer>
    </div>
  );
}
