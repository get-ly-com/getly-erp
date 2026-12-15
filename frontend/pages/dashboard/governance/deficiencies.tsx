import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { Card, GovPage, Loading, PersonSelect, Pill, Stat, Tabs, confirmDelete, day, todayIso, useRpc } from '@/components/GovKit';
import type { Person } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Deficiencies() {
  return <AppShell><DeficienciesApp /></AppShell>;
}

type Level = 'material_weakness' | 'significant' | 'deficiency';
type Step = { id: string; step: string; due_on: string | null; done_on: string | null };
type Def = {
  id: string; ref: number; title: string; description: string; control_id: string | null; control: string | null; found_on: string; found_by: string;
  likelihood: string; impact: string; compensated: boolean; owner_id: string | null; owner: string | null; target_date: string | null;
  status: 'open' | 'remediating' | 'retest' | 'closed'; retest_passed_on: string | null; closed_on: string | null; closing_note: string;
  severity: { level: Level; why: string }; overdue: boolean; steps: Step[];
};
type Data = { people: Person[]; controls: { id: string; title: string }[]; deficiencies: Def[] };

const LEVEL: Record<Level, { label: string; tone: 'bad' | 'warn' | 'info' }> = {
  material_weakness: { label: 'Material weakness', tone: 'bad' }, significant: { label: 'Significant deficiency', tone: 'warn' }, deficiency: { label: 'Deficiency', tone: 'info' }
};
const STATUS: Record<Def['status'], string> = { open: 'Open', remediating: 'Being fixed', retest: 'Ready to retest', closed: 'Closed' };
const LIKELIHOOD: Record<string, string> = { remote: 'Unlikely', reasonably_possible: 'Could happen', probable: 'Likely' };
const IMPACT: Record<string, string> = { minor: 'Small', more_than_minor: 'More than small', material: 'Big enough to mislead (material)' };
const TITLE = 'Control failures (SOX)';
const LINE = 'When a control fails a test, log it here, plan the fix step by step, and close it only after a retest passes. Severity is worked out by fixed rules, and each one says why.';

function DeficienciesApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Data>('df8352_list');
  const [tab, setTab] = useState<'open' | 'closed'>('open');
  const [editing, setEditing] = useState<Def | 'new' | null>(null);
  const [closing, setClosing] = useState<Def | null>(null);
  const [newStep, setNewStep] = useState<Record<string, string>>({});
  const { busy, run } = useSubmit();
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const open = data.deficiencies.filter((d) => d.status !== 'closed');
  const shown = tab === 'open' ? open : data.deficiencies.filter((d) => d.status === 'closed');
  const level = (l: Level) => open.filter((d) => d.severity.level === l).length;

  const step = (d: Def, action: 'add' | 'done' | 'undo' | 'remove', s?: Step) => run(async () => {
    try {
      await rpc('grc', 'df8352_step', { p_deficiency: d.id, p_action: action, p_step: s?.id || null, p_text: action === 'add' ? newStep[d.id] : null, p_due: null });
      if (action === 'add') setNewStep((now) => ({ ...now, [d.id]: '' }));
      reload();
    } catch (err: any) { toast.error('Couldn’t update the fix plan', { detail: err.message }); }
  });

  return (
    <GovPage title={TITLE} line={LINE} actions={canEdit ? <button className="primary" onClick={() => setEditing('new')}>Log a control failure</button> : undefined}>
      <div className="stats">
        <Stat label="Material weaknesses" value={level('material_weakness')} tone={level('material_weakness') ? 'bad' : 'good'} note="Must be disclosed" />
        <Stat label="Significant deficiencies" value={level('significant')} tone={level('significant') ? 'warn' : undefined} note="Tell the audit committee" />
        <Stat label="Other open" value={level('deficiency')} />
        <Stat label="Past target date" value={open.filter((d) => d.overdue).length} tone={open.some((d) => d.overdue) ? 'bad' : 'good'} />
      </div>
      <Tabs value={tab} onChange={(v) => setTab(v as 'open' | 'closed')} options={[{ id: 'open', label: `Open (${open.length})` }, { id: 'closed', label: 'Closed' }]} />
      {shown.length === 0 ? (
        <div className="card"><EmptyState tone={tab === 'open' ? 'done' : 'plain'} icon="shield" title={tab === 'open' ? 'No open control failures' : 'Nothing closed yet'} line={tab === 'open' ? 'When a control test fails, log it here so the fix is tracked to the end.' : 'Closed failures stay here as an audit record.'} /></div>
      ) : shown.map((d) => (
        <Card key={d.id} title={`#${d.ref} ${d.title}`} aside={<><Pill tone={LEVEL[d.severity.level].tone}>{LEVEL[d.severity.level].label}</Pill> <Pill tone={d.status === 'closed' ? 'good' : d.overdue ? 'bad' : 'muted'}>{d.overdue ? 'Past target' : STATUS[d.status]}</Pill></>}>
          {d.description && <p className="small">{d.description}</p>}
          <p className="muted small">{[d.control && `Control: ${d.control}`, `found ${day(d.found_on)} by ${d.found_by}`, d.owner && `owner ${d.owner}`, d.target_date && `fix by ${day(d.target_date)}`].filter(Boolean).join(' · ')}</p>
          <p className="small">Why {LEVEL[d.severity.level].label.toLowerCase()}: {d.severity.why} (Chance: {LIKELIHOOD[d.likelihood]}; size: {IMPACT[d.impact]}{d.compensated ? '; another control covers it' : ''}.)</p>
          <strong className="small">Fix plan</strong>
          {d.steps.length === 0 ? <p className="muted small">No steps yet. Add the first one to start the fix.</p> : (
            <ul className={g.list}>
              {d.steps.map((s) => (
                <li key={s.id}>
                  <div className={g.grow}><span style={s.done_on ? { textDecoration: 'line-through' } : undefined}>{s.step}</span>{s.done_on && <span className="muted small">Done {day(s.done_on)}</span>}</div>
                  {canEdit && d.status !== 'closed' && <span className={g.actions}>
                    <button className="small" disabled={busy} onClick={() => step(d, s.done_on ? 'undo' : 'done', s)}>{s.done_on ? 'Reopen' : 'Done'}</button>
                    <button className="small ghost" disabled={busy} onClick={() => step(d, 'remove', s)}>Remove</button>
                  </span>}
                </li>
              ))}
            </ul>
          )}
          {canEdit && d.status !== 'closed' && (
            <div className="form-actions">
              <input style={{ flex: 1 }} maxLength={500} value={newStep[d.id] || ''} onChange={(e) => setNewStep((now) => ({ ...now, [d.id]: e.target.value }))} placeholder="Add a fix step, e.g. Add a second approver for payments over 5,000" />
              <button className="small" disabled={busy || !(newStep[d.id] || '').trim()} onClick={() => step(d, 'add')}>Add step</button>
              <button className="small ghost" onClick={() => setEditing(d)}>Edit</button>
              {d.status === 'retest' && <button className="small primary" onClick={() => setClosing(d)}>Retest passed, close</button>}
            </div>
          )}
          {d.status === 'closed' && <p className="small">Closed {day(d.closed_on)} after retest on {day(d.retest_passed_on)}: {d.closing_note}</p>}
        </Card>
      ))}
      {editing && <DefForm def={editing === 'new' ? null : editing} data={data} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); reload(); }} />}
      {closing && <CloseForm def={closing} onClose={() => setClosing(null)} onSaved={() => { setClosing(null); reload(); }} />}
    </GovPage>
  );
}

function CloseForm({ def, onClose, onSaved }: { def: Def; onClose: () => void; onSaved: () => void }) {
  const [on, setOn] = useState(todayIso());
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'df8352_close', { p_id: def.id, p_retest_on: on, p_note: note }); toast.success(`#${def.ref} closed`); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Close #${def.ref}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Retest passed on<input required type="date" max={todayIso()} value={on} onChange={(e) => setOn(e.target.value)} /></label>
        <label>How the retest showed it now works<textarea required minLength={5} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Tested 25 payments in January, all had two approvals." /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Close it</button></div>
      </form>
    </Modal>
  );
}

function DefForm({ def, data, onClose, onSaved }: { def: Def | null; data: Data; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    title: def?.title || '', description: def?.description || '', control_id: def?.control_id || '', found_on: def?.found_on || todayIso(),
    found_by: def?.found_by || 'internal test', likelihood: def?.likelihood || 'remote', impact: def?.impact || 'minor',
    compensated: def?.compensated ?? false, owner_id: def?.owner_id || '', target_date: def?.target_date || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string | boolean) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'df8352_save', { p_id: def?.id || null, p_data: form }); toast.success('Saved'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = async () => {
    if (!def || !(await confirmDelete(`#${def.ref}`))) return;
    run(async () => { try { await rpc('grc', 'df8352_delete', { p_id: def.id }); onSaved(); } catch (err: any) { setError(err.message); } });
  };
  return (
    <Modal title={def ? `Edit #${def.ref}` : 'Log a control failure'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>What went wrong<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="e.g. Three payments approved by the same person who raised them" /></label>
        <label>Details<textarea maxLength={4000} value={form.description} onChange={(e) => set('description', e.target.value)} /></label>
        <div className="form-grid">
          <label>Control<select value={form.control_id} onChange={(e) => set('control_id', e.target.value)}><option value="">Not linked</option>{data.controls.map((c) => <option key={c.id} value={c.id}>{c.title}</option>)}</select></label>
          <label>Found on<input type="date" value={form.found_on} onChange={(e) => set('found_on', e.target.value)} /></label>
          <label>Found by<select value={form.found_by} onChange={(e) => set('found_by', e.target.value)}>{['internal test', 'external auditor', 'management review', 'self-reported'].map((v) => <option key={v} value={v}>{v}</option>)}</select></label>
          <label>Chance it causes an error<select value={form.likelihood} onChange={(e) => set('likelihood', e.target.value)}>{Object.entries(LIKELIHOOD).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>How big that error could be<select value={form.impact} onChange={(e) => set('impact', e.target.value)}>{Object.entries(IMPACT).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <PersonSelect people={data.people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
          <label>Fix by<input type="date" value={form.target_date} onChange={(e) => set('target_date', e.target.value)} /></label>
        </div>
        <label className="row"><input type="checkbox" checked={form.compensated} onChange={(e) => set('compensated', e.target.checked)} /> Another control would still catch the error</label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {def && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
