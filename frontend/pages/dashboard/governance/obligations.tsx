import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { Card, FREQUENCY, GovPage, Loading, PersonSelect, Pill, Stat, Tabs, confirmDelete, day, monthYear, todayIso, useRpc } from '@/components/GovKit';
import type { Person } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Obligations() {
  return <AppShell><ObligationsApp /></AppShell>;
}

type Obligation = {
  id: string; title: string; regulation: string; clause: string; regulator: string; country: string; frequency: string;
  next_due: string | null; remind_days: number; owner_id: string | null; owner: string | null; control_id: string | null; control: string | null;
  active: boolean; note: string; last_done: string | null; times_done: number; late_count: number; status: 'late' | 'soon' | 'ok' | 'paused' | 'done'; why: string;
};
type CalEvent = { kind: 'obligation' | 'key_date'; id: string; title: string; detail: string; due_on: string; late: boolean };
type Data = { obligations: Obligation[]; calendar: CalEvent[]; people: Person[]; controls: { id: string; title: string }[] };
type View = 'register' | 'calendar' | 'by_law';

const FREQ: Record<string, string> = { once: 'Once', ...FREQUENCY };
const STATUS: Record<Obligation['status'], { label: string; tone: 'good' | 'warn' | 'bad' | 'muted' }> = {
  late: { label: 'Late', tone: 'bad' }, soon: { label: 'Due soon', tone: 'warn' }, ok: { label: 'On track', tone: 'good' },
  paused: { label: 'Paused', tone: 'muted' }, done: { label: 'Done', tone: 'good' }
};
const TITLE = 'Obligations and calendar';
const LINE = 'Everything a law or regulator makes you do, where it comes from, how often, and who does it. The calendar shows the next 12 months, with your key dates too.';

function ObligationsApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Data>('ob8350_list');
  const [view, setView] = useState<View>('register');
  const [editing, setEditing] = useState<Obligation | 'new' | null>(null);
  const [doing, setDoing] = useState<Obligation | null>(null);
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const obs = data.obligations;
  const count = (s: Obligation['status']) => obs.filter((o) => o.status === s).length;
  const laws = Array.from(new Set(obs.map((o) => o.regulation || 'No law named'))).sort();

  const row = (o: Obligation) => (
    <li key={o.id}>
      <div className={g.grow}>
        <strong>{o.title}</strong>
        <span className="muted small">
          {[o.regulation && `${o.regulation}${o.clause ? ` ${o.clause}` : ''}`, o.regulator, FREQ[o.frequency], o.next_due && `next due ${day(o.next_due)}`, o.owner].filter(Boolean).join(' · ')}
        </span>
        <span className="small">Why: {o.why}{o.late_count > 0 ? ` Done late ${o.late_count} time${o.late_count === 1 ? '' : 's'} before.` : ''}</span>
        {o.control && <span className="muted small">Proved by control: {o.control}</span>}
      </div>
      <span className={g.actions}>
        <Pill tone={STATUS[o.status].tone}>{STATUS[o.status].label}</Pill>
        {canEdit && o.active && o.next_due && <button className="small" onClick={() => setDoing(o)}>Mark done</button>}
        {canEdit && <button className="small ghost" onClick={() => setEditing(o)}>Edit</button>}
      </span>
    </li>
  );

  const months = Array.from(new Set(data.calendar.map((e) => e.due_on.slice(0, 7))));

  return (
    <GovPage title={TITLE} line={LINE} actions={canEdit ? <button className="primary" onClick={() => setEditing('new')}>Add obligation</button> : undefined}>
      <div className="stats">
        <Stat label="Late" value={count('late')} tone={count('late') ? 'bad' : 'good'} note={count('late') ? 'Past due and not done' : 'Nothing late'} />
        <Stat label="Due soon" value={count('soon')} tone={count('soon') ? 'warn' : undefined} note="Inside the reminder window" />
        <Stat label="On track" value={count('ok')} tone="good" />
        <Stat label="Laws and rules covered" value={laws.length} />
      </div>
      <Tabs value={view} onChange={(v) => setView(v as View)} options={[{ id: 'register', label: 'Register' }, { id: 'calendar', label: 'Calendar' }, { id: 'by_law', label: 'By law' }]} />
      {obs.length === 0 && view !== 'calendar' ? (
        <div className="card"><EmptyState icon="shield" title="No obligations yet" line="Add the duties you must meet, such as a VAT return every quarter or a yearly data protection fee, and ErpJoy tracks each due date." action={canEdit ? { label: 'Add obligation', onClick: () => setEditing('new') } : undefined} /></div>
      ) : view === 'register' ? (
        <Card title="All obligations" aside={`${obs.length}`}><ul className={g.list}>{obs.map(row)}</ul></Card>
      ) : view === 'by_law' ? (
        laws.map((law) => {
          const list = obs.filter((o) => (o.regulation || 'No law named') === law);
          return <Card key={law} title={law} aside={`${list.length}`}><ul className={g.list}>{list.map(row)}</ul></Card>;
        })
      ) : months.length === 0 ? (
        <div className="card"><EmptyState icon="clock" title="Nothing in the next 12 months" line="Add obligations or key dates with a due date and they show here." /></div>
      ) : (
        months.map((m) => {
          const list = data.calendar.filter((e) => e.due_on.startsWith(m));
          return (
            <Card key={m} title={monthYear(m)} aside={`${list.length}`}>
              <ul className={g.list}>
                {list.map((e, i) => (
                  <li key={`${e.id}-${i}`}>
                    <div className={g.grow}><strong>{e.title}</strong><span className="muted small">{e.kind === 'obligation' ? `Obligation${e.detail ? ` · ${e.detail}` : ''}` : 'Key date'} · {day(e.due_on)}</span></div>
                    {e.late ? <Pill tone="bad">Late</Pill> : <Pill tone="muted">{day(e.due_on)}</Pill>}
                  </li>
                ))}
              </ul>
            </Card>
          );
        })
      )}
      {editing && <ObligationForm ob={editing === 'new' ? null : editing} data={data} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); reload(); }} />}
      {doing && <DoneForm ob={doing} onClose={() => setDoing(null)} onSaved={() => { setDoing(null); reload(); }} />}
    </GovPage>
  );
}

function DoneForm({ ob, onClose, onSaved }: { ob: Obligation; onClose: () => void; onSaved: () => void }) {
  const [doneOn, setDoneOn] = useState(todayIso());
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const next = await rpc<string | null>('grc', 'ob8350_done', { p_id: ob.id, p_done_on: doneOn, p_note: note });
        toast.success(`${ob.title} done`, { detail: next ? `Next due ${day(next)}.` : 'A one-off, so nothing more is due.' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Mark done: ${ob.title}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Done on<input required type="date" value={doneOn} max={todayIso()} onChange={(e) => setDoneOn(e.target.value)} /></label>
        <label>Note (reference number, who filed it)<textarea maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Mark done</button></div>
      </form>
    </Modal>
  );
}

function ObligationForm({ ob, data, onClose, onSaved }: { ob: Obligation | null; data: Data; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    title: ob?.title || '', regulation: ob?.regulation || '', clause: ob?.clause || '', regulator: ob?.regulator || '', country: ob?.country || '',
    frequency: ob?.frequency || 'yearly', next_due: ob?.next_due || '', remind_days: String(ob?.remind_days ?? 14),
    owner_id: ob?.owner_id || '', control_id: ob?.control_id || '', active: ob?.active ?? true, note: ob?.note || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string | boolean) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'ob8350_save', { p_id: ob?.id || null, p_data: form }); toast.success('Saved'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = async () => {
    if (!ob || !(await confirmDelete(ob.title))) return;
    run(async () => { try { await rpc('grc', 'ob8350_delete', { p_id: ob.id }); onSaved(); } catch (err: any) { setError(err.message); } });
  };
  return (
    <Modal title={ob ? 'Edit obligation' : 'Add obligation'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>What you must do<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="e.g. File the quarterly VAT return" /></label>
        <div className="form-grid">
          <label>Law or rule<input maxLength={200} value={form.regulation} onChange={(e) => set('regulation', e.target.value)} placeholder="e.g. VAT Act 1994" /></label>
          <label>Section or clause<input maxLength={100} value={form.clause} onChange={(e) => set('clause', e.target.value)} placeholder="e.g. s.25" /></label>
          <label>Regulator<input maxLength={200} value={form.regulator} onChange={(e) => set('regulator', e.target.value)} placeholder="e.g. HMRC" /></label>
          <label>Country<input maxLength={60} value={form.country} onChange={(e) => set('country', e.target.value)} /></label>
          <label>How often<select value={form.frequency} onChange={(e) => set('frequency', e.target.value)}>{Object.entries(FREQ).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Next due<input type="date" value={form.next_due} onChange={(e) => set('next_due', e.target.value)} /></label>
          <label>Remind<select value={form.remind_days} onChange={(e) => set('remind_days', e.target.value)}>{[0, 7, 14, 30, 60, 90].map((d) => <option key={d} value={d}>{d === 0 ? 'On the day' : `${d} days before`}</option>)}</select></label>
          <PersonSelect people={data.people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
          <label>Control that proves it<select value={form.control_id} onChange={(e) => set('control_id', e.target.value)}><option value="">None</option>{data.controls.map((c) => <option key={c.id} value={c.id}>{c.title}</option>)}</select></label>
        </div>
        {ob && <label className="row"><input type="checkbox" checked={form.active} onChange={(e) => set('active', e.target.checked)} /> Still applies to us</label>}
        <label>Notes<textarea maxLength={2000} value={form.note} onChange={(e) => set('note', e.target.value)} /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {ob && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
