import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { CONTROL_STATE, Card, GovPage, ListFilter, Loading, Person, PersonSelect, Pill, Stat, confirmDelete, day, dueText, hasText, openRow, todayIso, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';
import s from '@/styles/risks.module.css';

export default function Risks() {
  return <AppShell><RisksApp /></AppShell>;
}

type Band = 'low' | 'medium' | 'high' | 'critical';
type LinkedControl = { link_id: string; control_id: string; kind: 'compliance' | 'legacy'; ref: number; title: string; state: string | null };
type Action = { id: string; title: string; note: string; owner_id: string | null; owner: string | null; due_on: string | null; status: 'open' | 'in_progress' | 'done'; done_at: string | null };
type Risk = {
  id: string; ref: number; title: string; description: string; category: string; owner_id: string | null; owner: string | null;
  inherent_likelihood: number; inherent_impact: number; inherent_score: number; inherent_band: Band;
  residual_likelihood: number; residual_impact: number; residual_score: number; residual_band: Band;
  appetite: 'within' | 'outside' | null; treatment: string; treatment_note: string; status: 'open' | 'closed';
  review_months: number; last_reviewed_on: string | null; last_review_note: string; last_reviewed_by: string | null;
  next_review_on: string; closed_on: string | null; updated_at: string; controls: LinkedControl[]; actions: Action[];
};
type ControlOption = { kind: 'compliance' | 'legacy'; id: string; ref: number; title: string };
type Data = {
  risks: Risk[]; controls: ControlOption[]; people: Person[]; can_manage: boolean;
  stats: { open: number; high: number; critical: number; outside: number; overdue: number; no_owner: number; open_actions: number; late_actions: number };
};

const CATEGORY: Record<string, string> = {
  strategic: 'Strategic', financial: 'Financial', operational: 'Operational', compliance: 'Legal and compliance', cyber: 'Cyber and IT',
  people: 'People', health_safety: 'Health and safety', third_party: 'Suppliers and partners', reputational: 'Reputation',
  environmental: 'Environmental', other: 'Other'
};
const LIKELIHOOD = ['', 'Rare', 'Unlikely', 'Possible', 'Likely', 'Almost certain'];
const IMPACT = ['', 'Minimal', 'Minor', 'Moderate', 'Major', 'Severe'];
const BAND: Record<Band, { label: string; tone: 'good' | 'warn' | 'bad' | 'muted' }> = {
  low: { label: 'Low', tone: 'good' }, medium: { label: 'Medium', tone: 'warn' }, high: { label: 'High', tone: 'bad' }, critical: { label: 'Critical', tone: 'bad' }
};
const TREATMENT: Record<string, string> = { mitigate: 'Reduce it', accept: 'Accept it', transfer: 'Transfer it', avoid: 'Avoid it' };
const MONTHS: Record<number, string> = { 1: 'Every month', 3: 'Every 3 months', 6: 'Every 6 months', 12: 'Every year' };
const ACTION_STATUS: Record<Action['status'], { label: string; tone: 'good' | 'warn' | 'info' }> = {
  open: { label: 'Open', tone: 'warn' }, in_progress: { label: 'In progress', tone: 'info' }, done: { label: 'Done', tone: 'good' }
};
const bandOf = (score: number): Band => (score >= 15 ? 'critical' : score >= 10 ? 'high' : score >= 5 ? 'medium' : 'low');

function Score({ score, band }: { score: number; band: Band }) {
  return <span className={s.score}><b className={s[band]}>{score}</b><span className="small">{BAND[band].label}</span></span>;
}

type View = 'open' | 'high' | 'outside' | 'overdue' | 'closed' | 'all';
type Cell = { l: number; i: number } | null;
const TITLE = 'Risk register';
const LINE = 'Every risk the company faces, scored before and after controls, with an owner, the controls that keep it in check, the actions to bring it down and a regular review.';

function RisksApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Data>('risk_register');
  const [openId, setOpenId] = useState<string | null>(null);
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('open');
  const [cell, setCell] = useState<Cell>(null);
  const [editing, setEditing] = useState<Risk | 'new' | null>(null);

  useEffect(() => {
    if (typeof router.query.id === 'string') setOpenId(router.query.id);
  }, [router.query.id]);

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const today = todayIso();
  const overdue = (r: Risk) => r.status === 'open' && r.next_review_on < today;
  const openRisks = data.risks.filter((r) => r.status === 'open');

  const matching = data.risks.filter((r) => hasText(q, `R-${r.ref}`, r.title, r.description, r.owner, CATEGORY[r.category])
    && (!cell || (r.status === 'open' && r.residual_likelihood === cell.l && r.residual_impact === cell.i)));
  const inView = (r: Risk, v: View) => v === 'all' || (v === 'closed' ? r.status === 'closed' : r.status === 'open' && (
    v === 'open' || (v === 'high' ? r.residual_score >= 10 : v === 'outside' ? r.appetite === 'outside' : overdue(r))));
  const shown = matching.filter((r) => inView(r, view));
  const viewCount = (v: View) => matching.filter((r) => inView(r, v)).length;
  const open = data.risks.find((r) => r.id === openId) || null;

  const pickCell = (l: number, i: number) => {
    const same = cell && cell.l === l && cell.i === i;
    setCell(same ? null : { l, i });
    if (!same && view === 'closed') setView('open');
  };
  const clearFilters = () => { setQ(''); setView('open'); setCell(null); };

  return (
    <GovPage title={TITLE} line={LINE} actions={canEdit ? <button className="primary" onClick={() => setEditing('new')}>New risk</button> : undefined}>
      <div className="stats">
        <Stat label="Open risks" value={data.stats.open} note={data.stats.no_owner ? `${data.stats.no_owner} without an owner` : `${data.risks.length - data.stats.open} closed`} tone={data.stats.no_owner ? 'warn' : undefined} />
        <Stat label="High or critical" value={data.stats.high} tone={data.stats.critical ? 'bad' : data.stats.high ? 'warn' : 'good'}
          note={data.stats.critical ? `${data.stats.critical} critical, after controls` : 'Scored after controls'} />
        <Stat label="Outside appetite" value={data.stats.outside} tone={data.stats.outside ? 'bad' : 'good'}
          note={data.stats.outside ? 'More risk than the company is willing to carry' : 'Every assessed risk is within appetite'} />
        <Stat label="Reviews overdue" value={data.stats.overdue} tone={data.stats.overdue ? 'warn' : 'good'}
          note={data.stats.late_actions ? `${data.stats.late_actions} of ${data.stats.open_actions} open actions are late` : `${data.stats.open_actions} open ${data.stats.open_actions === 1 ? 'action' : 'actions'}`} />
      </div>

      {data.risks.length === 0 ? (
        <div className="card">
          <EmptyState icon="governance" title="No risks recorded yet" line="Start with the five things that would hurt the company most, such as losing a key customer, a cyber attack or running short of cash. Score each one, give it an owner and set a review."
            action={canEdit ? { label: 'New risk', onClick: () => setEditing('new') } : undefined} />
        </div>
      ) : (
        <>
          <div className={g.grid2}>
            <Card title="Heat map" aside={`${openRisks.length} open, after controls`}>
              <HeatMap risks={openRisks} cell={cell} onPick={pickCell} />
            </Card>
            <Card title="By rating" aside="Open risks, after controls">
              <ul className={g.list}>
                {(['critical', 'high', 'medium', 'low'] as Band[]).map((b) => {
                  const list = openRisks.filter((r) => r.residual_band === b);
                  return (
                    <li key={b}>
                      <div className={g.grow}><strong>{BAND[b].label}</strong><span className="muted small">{b === 'critical' ? 'Score 15 to 25' : b === 'high' ? 'Score 10 to 14' : b === 'medium' ? 'Score 5 to 9' : 'Score 1 to 4'}</span></div>
                      <span className={s.score}><b className={s[b]}>{list.length}</b></span>
                    </li>
                  );
                })}
              </ul>
              <p className="muted small" style={{ margin: 'var(--s-3) 0 0' }}>Score is likelihood times impact, each from 1 to 5. Inherent is before any controls; residual is what is left with today’s controls.</p>
            </Card>
          </div>

          <div className="card table-wrap">
            <ListFilter<View> q={q} onQ={setQ} placeholder="Search risks" value={view} onChange={setView} shown={shown.length} noun="risks"
              options={[{ value: 'open', label: `Open (${viewCount('open')})` }, { value: 'high', label: `High or critical (${viewCount('high')})` },
                { value: 'outside', label: `Outside appetite (${viewCount('outside')})` }, { value: 'overdue', label: `Review overdue (${viewCount('overdue')})` },
                { value: 'closed', label: `Closed (${viewCount('closed')})` }, { value: 'all', label: `All (${viewCount('all')})` }]} />
            {cell && (
              <div className={s.cellFilter}>
                <span>Showing open risks rated <strong>{LIKELIHOOD[cell.l].toLowerCase()}</strong> ({cell.l}) and <strong>{IMPACT[cell.i].toLowerCase()}</strong> impact ({cell.i})</span>
                <button type="button" className="small" onClick={() => setCell(null)}>Clear</button>
              </div>
            )}
            {shown.length === 0 ? <EmptyState compact icon="governance" title="No risks match" line="Try another search, filter or heat map square." action={{ label: 'Clear filters', onClick: clearFilters }} /> : (
              <table>
                <thead><tr><th>Ref</th><th>Risk</th><th>Owner</th><th>Inherent</th><th>Residual</th><th>Appetite</th><th>Actions</th><th>Next review</th><th>Status</th></tr></thead>
                <tbody>
                  {shown.map((r) => {
                    const openActions = r.actions.filter((a) => a.status !== 'done').length;
                    return (
                      <tr key={r.id} {...openRow(() => setOpenId(r.id))}>
                        <td className="muted">R-{r.ref}</td>
                        <td className="wrap"><strong>{r.title}</strong><div className="muted small">{CATEGORY[r.category] || r.category}{r.controls.length ? ` · ${r.controls.length} ${r.controls.length === 1 ? 'control' : 'controls'}` : ''}</div></td>
                        <td>{r.owner || <span className={g.warn}>No owner</span>}</td>
                        <td><Score score={r.inherent_score} band={r.inherent_band} /></td>
                        <td><Score score={r.residual_score} band={r.residual_band} /></td>
                        <td>{r.appetite ? <Pill tone={r.appetite === 'within' ? 'good' : 'bad'}>{r.appetite === 'within' ? 'Within' : 'Outside'}</Pill> : <span className="muted small">Not set</span>}</td>
                        <td>{r.actions.length === 0 ? <span className="muted small">None</span> : openActions ? <Pill tone="warn">{openActions} open</Pill> : <Pill tone="good">All done</Pill>}</td>
                        <td>{r.status === 'open' ? <span className={overdue(r) ? g.bad : ''}>{day(r.next_review_on)}</span> : <span className="muted">-</span>}</td>
                        <td><Pill tone={r.status === 'open' ? 'info' : 'muted'}>{r.status === 'open' ? 'Open' : 'Closed'}</Pill></td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            )}
          </div>
        </>
      )}

      <Drawer open={!!open} title={open ? open.title : ''} subtitle={open ? `R-${open.ref} · ${CATEGORY[open.category] || open.category}${open.status === 'closed' ? ' · closed' : ''}` : ''} width={680}
        onClose={() => { setOpenId(null); if (router.query.id) router.replace('/dashboard/governance/risks', undefined, { shallow: true }); }}
        footer={open && canEdit ? <button onClick={() => setEditing(open)}>Edit</button> : undefined}>
        {open && <RiskDetail risk={open} controls={data.controls} people={data.people} canEdit={canEdit} onChanged={reload} />}
      </Drawer>

      {editing && <RiskForm risk={editing === 'new' ? null : editing} people={data.people} canDelete={data.can_manage} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); reload(); setOpenId(id); }} onDeleted={() => { setEditing(null); setOpenId(null); reload(); }} />}
    </GovPage>
  );
}

function HeatMap({ risks, cell, onPick }: { risks: Risk[]; cell: Cell; onPick: (l: number, i: number) => void }) {
  const count = (l: number, i: number) => risks.filter((r) => r.residual_likelihood === l && r.residual_impact === i).length;
  return (
    <div>
      <div className={s.heatWrap}>
        <span className={s.axisY} aria-hidden="true">Likelihood</span>
        <div className={s.heat} role="group" aria-label="Open risks by likelihood and impact after controls. Choose a square to show those risks.">
          {[5, 4, 3, 2, 1].map((l) => (
            <div key={l} style={{ display: 'contents' }}>
              <span className={s.label} title={LIKELIHOOD[l]}>{l}</span>
              {[1, 2, 3, 4, 5].map((i) => {
                const n = count(l, i);
                const band = bandOf(l * i);
                const on = !!cell && cell.l === l && cell.i === i;
                return (
                  <button key={i} type="button" className={`${s.cell} ${s[band]} ${n ? '' : s.empty}`} aria-pressed={on} disabled={!n && !on}
                    aria-label={`${LIKELIHOOD[l]} (${l}) and ${IMPACT[i].toLowerCase()} impact (${i}), score ${l * i}, ${BAND[band].label.toLowerCase()}: ${n} ${n === 1 ? 'risk' : 'risks'}`}
                    title={`${LIKELIHOOD[l]} x ${IMPACT[i]} = ${l * i}`} onClick={() => onPick(l, i)}>
                    {n || '·'}
                  </button>
                );
              })}
            </div>
          ))}
          <span />
          {[1, 2, 3, 4, 5].map((i) => <span key={i} className={s.label} title={IMPACT[i]}>{i}</span>)}
        </div>
        <span className={s.axisX} aria-hidden="true">Impact</span>
      </div>
      <div className={s.key}>
        {(['low', 'medium', 'high', 'critical'] as Band[]).map((b) => <span key={b}><i className={s[b]} aria-hidden="true" />{BAND[b].label}</span>)}
      </div>
    </div>
  );
}

function RiskDetail({ risk, controls, people, canEdit, onChanged }: { risk: Risk; controls: ControlOption[]; people: Person[]; canEdit: boolean; onChanged: () => void }) {
  const { busy, run } = useSubmit();
  const [months, setMonths] = useState(String(risk.review_months));
  const [note, setNote] = useState('');
  const [pick, setPick] = useState('');
  const due = risk.status === 'open' && risk.next_review_on < todayIso();

  useEffect(() => { setMonths(String(risk.review_months)); setNote(''); setPick(''); }, [risk.id, risk.review_months]);

  const reviewed = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const next = await rpc<string>('grc', 'review_risk', { p_id: risk.id, p_months: Number(months), p_note: note || null });
        toast.success('Marked as reviewed', { detail: `Next review ${day(next)}.` });
        setNote('');
        onChanged();
      } catch (err: any) { toast.error('Couldn’t mark it reviewed', { detail: err.message }); }
    });
  };
  const link = (e: FormEvent) => {
    e.preventDefault();
    if (!pick) return;
    run(async () => {
      try { await rpc('grc', 'link_risk_control', { p_risk: risk.id, p_control: pick }); toast.success('Control linked'); setPick(''); onChanged(); } catch (err: any) { toast.error('Couldn’t link it', { detail: err.message }); }
    });
  };
  const unlink = (c: LinkedControl) => run(async () => {
    try { await rpc('grc', 'delete_risk_record', { p_kind: 'control_link', p_id: c.link_id }); toast.success('Control unlinked'); onChanged(); } catch (err: any) { toast.error('Couldn’t unlink it', { detail: err.message }); }
  });
  const linked = new Set(risk.controls.map((c) => c.control_id));
  const available = controls.filter((c) => !linked.has(c.id));
  const compliance = available.filter((c) => c.kind === 'compliance');
  const legacy = available.filter((c) => c.kind === 'legacy');

  return (
    <div>
      {due && (
        <div className={g.section}>
          <p className="notice" style={{ margin: 0 }}>This risk was due for review on {day(risk.next_review_on)}. Check the scores, controls and actions with the owner, then mark it reviewed.</p>
        </div>
      )}
      {risk.status === 'open' && risk.appetite === 'outside' && (
        <div className={g.section}>
          <p className="notice" style={{ margin: 0 }}>This risk is outside appetite. Add actions to bring it down, or record why it is accepted.</p>
        </div>
      )}

      <div className={g.section}>
        <div className={s.levels}>
          <strong>Before controls (inherent)<Score score={risk.inherent_score} band={risk.inherent_band} /></strong>
          <span className="small">Likelihood {risk.inherent_likelihood}, {LIKELIHOOD[risk.inherent_likelihood].toLowerCase()}</span>
          <span className="small">Impact {risk.inherent_impact}, {IMPACT[risk.inherent_impact].toLowerCase()}</span>
        </div>
        <div className={s.levels}>
          <strong>With today’s controls (residual)<Score score={risk.residual_score} band={risk.residual_band} /></strong>
          <span className="small">Likelihood {risk.residual_likelihood}, {LIKELIHOOD[risk.residual_likelihood].toLowerCase()}</span>
          <span className="small">Impact {risk.residual_impact}, {IMPACT[risk.residual_impact].toLowerCase()}</span>
        </div>
        <dl className={g.kv}>
          <div><dt>Owner</dt><dd>{risk.owner || <span className={g.warn}>No owner</span>}</dd></div>
          <div><dt>Appetite</dt><dd className={risk.appetite === 'outside' ? g.bad : ''}>{risk.appetite === 'within' ? 'Within appetite' : risk.appetite === 'outside' ? 'Outside appetite' : 'Not set'}</dd></div>
          <div><dt>Response</dt><dd>{TREATMENT[risk.treatment] || risk.treatment}</dd></div>
          <div><dt>Status</dt><dd>{risk.status === 'open' ? 'Open' : `Closed ${risk.closed_on ? day(risk.closed_on) : ''}`}</dd></div>
        </dl>
      </div>

      {(risk.description || risk.treatment_note) && (
        <div className={g.section}>
          {risk.description && <><h4>What could happen</h4><p className={g.text}>{risk.description}</p></>}
          {risk.treatment_note && <><h4>How we handle it</h4><p className={g.text}>{risk.treatment_note}</p></>}
        </div>
      )}

      <div className={g.section}>
        <h4>Review<span className="muted small">{MONTHS[risk.review_months] || `Every ${risk.review_months} months`}</span></h4>
        <dl className={g.kv}>
          <div><dt>Last reviewed</dt><dd>{risk.last_reviewed_on ? `${day(risk.last_reviewed_on)}${risk.last_reviewed_by ? ` by ${risk.last_reviewed_by}` : ''}` : 'Not yet'}</dd></div>
          {risk.status === 'open' && <div><dt>Next review</dt><dd className={due ? g.bad : ''}>{day(risk.next_review_on)} ({dueText(risk.next_review_on).toLowerCase()})</dd></div>}
        </dl>
        {risk.last_review_note && <span className="muted small">Last review: {risk.last_review_note}</span>}
        {canEdit && risk.status === 'open' && (
          <form onSubmit={reviewed} className={g.fields}>
            <div className="form-grid">
              <label>Review every<select value={months} onChange={(e) => setMonths(e.target.value)}>{Object.entries(MONTHS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
              <label>Note (optional)<input maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="For example: scores unchanged, new supplier signed" /></label>
            </div>
            <div className="form-actions"><button className="primary small" disabled={busy}>Mark reviewed</button></div>
          </form>
        )}
      </div>

      <div className={g.section}>
        <h4>Controls<span className="muted small">{risk.controls.length}</span></h4>
        {risk.controls.length === 0 ? <span className="muted small">No controls linked. Link the checks that keep this risk down, such as a supplier review or a backup test.</span> : (
          <ul className={g.list}>
            {risk.controls.map((c) => {
              const st = c.state ? CONTROL_STATE[c.state] : null;
              return (
                <li key={c.link_id}>
                  <div className={g.grow}>
                    {c.kind === 'compliance' ? <Link href={`/dashboard/governance/controls?id=${c.control_id}`}>{c.title}</Link> : <strong>{c.title}</strong>}
                    <span className="muted small">C-{c.ref}{c.kind === 'legacy' ? ' · older control' : ''}</span>
                  </div>
                  {st && <Pill tone={st.tone}>{st.label}</Pill>}
                  {canEdit && <button className="small" disabled={busy} onClick={() => unlink(c)} aria-label={`Unlink ${c.title}`}>Unlink</button>}
                </li>
              );
            })}
          </ul>
        )}
        {canEdit && (available.length ? (
          <form onSubmit={link} className={g.row}>
            <label style={{ display: 'grid', gap: 6, fontSize: 'var(--text-sm)' }}>Link a control
              <select value={pick} onChange={(e) => setPick(e.target.value)}>
                <option value="">Choose a control</option>
                {compliance.length > 0 && <optgroup label="Controls and evidence">{compliance.map((c) => <option key={c.id} value={c.id}>C-{c.ref} {c.title}</option>)}</optgroup>}
                {legacy.length > 0 && <optgroup label="Older controls">{legacy.map((c) => <option key={c.id} value={c.id}>C-{c.ref} {c.title}</option>)}</optgroup>}
              </select>
            </label>
            <button className="small" disabled={busy || !pick}>Link</button>
          </form>
        ) : controls.length === 0 ? <span className="muted small">You have no controls yet. Add them in <Link href="/dashboard/governance/controls">Controls and evidence</Link>.</span> : null)}
      </div>

      <RiskActions risk={risk} people={people} canEdit={canEdit} onChanged={onChanged} />
    </div>
  );
}

function RiskActions({ risk, people, canEdit, onChanged }: { risk: Risk; people: Person[]; canEdit: boolean; onChanged: () => void }) {
  const blank = { title: '', owner_id: '', due_on: '' };
  const [form, setForm] = useState(blank);
  const [editing, setEditing] = useState<Action | null>(null);
  const { busy, run } = useSubmit();
  const save = (a: Partial<Action> & { id?: string }, done: string) => run(async () => {
    try {
      await rpc('grc', 'save_risk_action', { p_id: a.id || null, p_data: { risk_id: risk.id, ...a } });
      toast.success(done);
      setForm(blank);
      setEditing(null);
      onChanged();
    } catch (err: any) { toast.error('Couldn’t save the action', { detail: err.message }); }
  });
  const remove = (a: Action) => {
    if (!confirmDelete(`the action "${a.title}"`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_risk_record', { p_kind: 'action', p_id: a.id }); toast.success('Action deleted'); setEditing(null); onChanged(); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };
  const add = (e: FormEvent) => { e.preventDefault(); save({ title: form.title, owner_id: form.owner_id || null, due_on: form.due_on || null, status: 'open' }, 'Action added'); };
  const next = (st: Action['status']): Action['status'] => (st === 'open' ? 'in_progress' : st === 'in_progress' ? 'done' : 'open');
  const nextLabel = (st: Action['status']) => (st === 'open' ? 'Start' : st === 'in_progress' ? 'Done' : 'Reopen');
  const openCount = risk.actions.filter((a) => a.status !== 'done').length;
  const today = todayIso();

  return (
    <div className={g.section}>
      <h4>Actions<span className="muted small">{openCount} open of {risk.actions.length}</span></h4>
      {risk.actions.length > 0 && (
        <ul className={g.list}>
          {risk.actions.map((a) => editing?.id === a.id ? (
            <li key={a.id}>
              <form className={`${g.fields} ${g.grow}`} onSubmit={(e) => { e.preventDefault(); save({ id: a.id, title: editing.title, note: editing.note, owner_id: editing.owner_id || null, due_on: editing.due_on || null, status: editing.status }, 'Saved'); }}>
                <label>Action<input required maxLength={300} value={editing.title} onChange={(e) => setEditing({ ...editing, title: e.target.value })} /></label>
                <div className="form-grid">
                  <PersonSelect people={people} value={editing.owner_id || ''} onChange={(v) => setEditing({ ...editing, owner_id: v })} />
                  <label>Due<input type="date" value={editing.due_on || ''} onChange={(e) => setEditing({ ...editing, due_on: e.target.value })} /></label>
                  <label>Status<select value={editing.status} onChange={(e) => setEditing({ ...editing, status: e.target.value as Action['status'] })}>
                    {Object.entries(ACTION_STATUS).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}</select></label>
                </div>
                <label>Note<textarea maxLength={2000} value={editing.note} onChange={(e) => setEditing({ ...editing, note: e.target.value })} /></label>
                <div className="form-actions"><button type="button" className="danger" disabled={busy} onClick={() => remove(a)} style={{ marginRight: 'auto' }}>Delete</button><button type="button" onClick={() => setEditing(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
              </form>
            </li>
          ) : (
            <li key={a.id}>
              <div className={g.grow}>
                <strong style={a.status === 'done' ? { textDecoration: 'line-through', fontWeight: 400 } : undefined}>{a.title}</strong>
                <span className="muted small">
                  {a.owner || 'No owner'}
                  {a.status === 'done' ? ` · done ${day(a.done_at)}` : a.due_on ? <> · <span className={a.due_on < today ? g.bad : ''}>{dueText(a.due_on).toLowerCase()}</span></> : ''}
                  {a.note ? ` · ${a.note}` : ''}
                </span>
              </div>
              <Pill tone={a.status !== 'done' && a.due_on && a.due_on < today ? 'bad' : ACTION_STATUS[a.status].tone}>{ACTION_STATUS[a.status].label}</Pill>
              {canEdit && (
                <span className={g.actions}>
                  <button className="small" disabled={busy} onClick={() => setEditing(a)}>Edit</button>
                  <button className="small" disabled={busy} onClick={() => save({ id: a.id, title: a.title, owner_id: a.owner_id, due_on: a.due_on, status: next(a.status) }, a.status === 'in_progress' ? 'Marked done' : a.status === 'done' ? 'Reopened' : 'Started')}>{nextLabel(a.status)}</button>
                </span>
              )}
            </li>
          ))}
        </ul>
      )}
      {canEdit && (
        <form onSubmit={add} className={g.fields}>
          <label>New action<input required maxLength={300} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} placeholder="For example: sign a second supplier for packaging" /></label>
          <div className="form-grid">
            <PersonSelect people={people} value={form.owner_id} onChange={(v) => setForm({ ...form, owner_id: v })} />
            <label>Due<input type="date" value={form.due_on} onChange={(e) => setForm({ ...form, due_on: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button className="primary small" disabled={busy || !form.title.trim()}>Add action</button></div>
        </form>
      )}
    </div>
  );
}

function LevelSelect({ label, value, onChange, names }: { label: string; value: string; onChange: (v: string) => void; names: string[] }) {
  return (
    <label>{label}
      <select value={value} onChange={(e) => onChange(e.target.value)}>
        {[1, 2, 3, 4, 5].map((n) => <option key={n} value={n}>{n} {names[n]}</option>)}
      </select>
    </label>
  );
}

function RiskForm({ risk, people, canDelete, onClose, onSaved, onDeleted }: { risk: Risk | null; people: Person[]; canDelete: boolean; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void }) {
  const [form, setForm] = useState({
    title: risk?.title || '', category: risk?.category || 'operational', owner_id: risk?.owner_id || people.find((p) => p.is_me)?.id || '',
    description: risk?.description || '',
    inherent_likelihood: String(risk?.inherent_likelihood ?? 3), inherent_impact: String(risk?.inherent_impact ?? 3),
    residual_likelihood: String(risk?.residual_likelihood ?? 2), residual_impact: String(risk?.residual_impact ?? 3),
    appetite: risk?.appetite || '', treatment: risk?.treatment || 'mitigate', treatment_note: risk?.treatment_note || '',
    review_months: String(risk?.review_months ?? 3), next_review_on: risk?.next_review_on || '', status: risk?.status || 'open'
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const inherent = Number(form.inherent_likelihood) * Number(form.inherent_impact);
  const residual = Number(form.residual_likelihood) * Number(form.residual_impact);
  const tooHigh = residual > inherent;

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_risk', { p_id: risk?.id || null, p_data: form });
        toast.success(risk ? 'Saved' : 'Risk added', { detail: risk ? undefined : 'Link the controls that keep it down and add actions.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!risk || !confirmDelete(`R-${risk.ref} ${risk.title}, its control links and its actions. To keep the history, close it instead`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_risk_record', { p_kind: 'risk', p_id: risk.id }); toast.success('Risk deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={risk ? `Edit R-${risk.ref}` : 'New risk'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Title<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="For example: Our main supplier can’t deliver" /></label>
        <div className="form-grid">
          <label>Category<select value={form.category} onChange={(e) => set('category', e.target.value)}>{Object.entries(CATEGORY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
        </div>
        <label>What could happen<textarea maxLength={4000} value={form.description} onChange={(e) => set('description', e.target.value)} placeholder="The cause, what would happen and what it would cost" /></label>

        <div className={s.levels}>
          <strong>Before controls (inherent)<Score score={inherent} band={bandOf(inherent)} /></strong>
          <LevelSelect label="Likelihood" value={form.inherent_likelihood} onChange={(v) => set('inherent_likelihood', v)} names={LIKELIHOOD} />
          <LevelSelect label="Impact" value={form.inherent_impact} onChange={(v) => set('inherent_impact', v)} names={IMPACT} />
        </div>
        <div className={s.levels}>
          <strong>With today’s controls (residual)<Score score={residual} band={bandOf(residual)} /></strong>
          <LevelSelect label="Likelihood" value={form.residual_likelihood} onChange={(v) => set('residual_likelihood', v)} names={LIKELIHOOD} />
          <LevelSelect label="Impact" value={form.residual_impact} onChange={(v) => set('residual_impact', v)} names={IMPACT} />
        </div>
        {tooHigh && <span className={`small ${g.bad}`} role="alert">Residual risk can’t score higher than inherent risk. Lower the residual scores or raise the inherent ones.</span>}

        <div className="form-grid">
          <label>Appetite<select value={form.appetite} onChange={(e) => set('appetite', e.target.value)}>
            <option value="">Not set</option><option value="within">Within appetite</option><option value="outside">Outside appetite</option></select></label>
          <label>Response<select value={form.treatment} onChange={(e) => set('treatment', e.target.value)}>{Object.entries(TREATMENT).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Review<select value={form.review_months} onChange={(e) => set('review_months', e.target.value)}>{Object.entries(MONTHS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Next review<input type="date" value={form.next_review_on} onChange={(e) => set('next_review_on', e.target.value)} /></label>
          {risk && <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}><option value="open">Open</option><option value="closed">Closed</option></select></label>}
        </div>
        {!form.appetite && bandOf(residual) !== 'low' && bandOf(residual) !== 'medium' && <span className="muted small" style={{ marginTop: -4 }}>A high or critical risk is usually outside appetite unless the board has accepted it.</span>}
        {!risk && !form.next_review_on && <span className="muted small" style={{ marginTop: -4 }}>Leave next review empty to set it from the review frequency.</span>}
        <label>How we handle it<textarea maxLength={2000} value={form.treatment_note} onChange={(e) => set('treatment_note', e.target.value)} placeholder="Why this response, and what keeps the risk at this level" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {risk && canDelete && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || tooHigh}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
