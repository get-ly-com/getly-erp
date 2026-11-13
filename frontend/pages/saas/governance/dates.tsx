import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { Card, GovPage, Loading, PersonSelect, Pill, Stat, confirmDelete, day, daysFrom, dueText, todayIso, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import type { Gov, KeyDate } from '@/lib/governance';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Dates() {
  return <AppShell><DatesApp /></AppShell>;
}

const KIND: Record<string, string> = { annual_return: 'Annual return', accounts: 'Accounts filing', tax: 'Tax return', agm: 'Shareholder meeting', licence: 'Licence or permit', other: 'Other' };
const TITLE = 'Key dates';
const LINE = 'Filings, tax returns, licence renewals and shareholder meetings for each company. You get an alert in the app before each one is due.';

function DatesApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Gov>('governance');
  const [editing, setEditing] = useState<KeyDate | 'new' | null>(null);
  const { busy, run } = useSubmit();
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const openDates = data.dates.filter((d) => !d.done_on);
  const late = openDates.filter((d) => (daysFrom(d.due_on) ?? 0) < 0);
  const soon = openDates.filter((d) => { const n = daysFrom(d.due_on) ?? 0; return n >= 0 && n <= 90; });
  const later = openDates.filter((d) => (daysFrom(d.due_on) ?? 0) > 90);
  const done = data.dates.filter((d) => d.done_on);

  const complete = (d: KeyDate) => run(async () => {
    try {
      const next = await rpc<string | null>('grc', 'complete_key_date', { p_id: d.id, p_done_on: todayIso() });
      toast.success(`${d.title} done`, { detail: next ? 'Next year’s date is added.' : undefined });
      reload();
    } catch (err: any) { toast.error('Couldn’t mark it done', { detail: err.message }); }
  });

  const section = (title: string, list: KeyDate[], tone: 'bad' | 'warn' | 'muted') => list.length > 0 && (
    <Card title={title} aside={`${list.length}`}>
      <ul className={g.list}>
        {list.map((d) => (
          <li key={d.id}>
            <div className={g.grow}>
              <strong>{d.title}</strong>
              <span className="muted small">{d.entity || 'All companies'} · {KIND[d.kind]} · due {day(d.due_on)}{d.repeats === 'yearly' ? ' · every year' : ''}{d.owner ? ` · ${d.owner}` : ''}</span>
              {d.note && <span className="small">{d.note}</span>}
            </div>
            <span className={g.actions}>
              <Pill tone={tone}>{dueText(d.due_on)}</Pill>
              {canEdit && <><button className="small" disabled={busy} onClick={() => complete(d)}>Mark done</button><button className="small ghost" onClick={() => setEditing(d)}>Edit</button></>}
            </span>
          </li>
        ))}
      </ul>
    </Card>
  );

  return (
    <GovPage title={TITLE} line={LINE} actions={canEdit ? <button className="primary" onClick={() => setEditing('new')}>Add key date</button> : undefined}>
      <div className="stats">
        <Stat label="Late" value={late.length} tone={late.length ? 'bad' : 'good'} note={late[0]?.title || 'Nothing late'} />
        <Stat label="Next 90 days" value={soon.length} tone={soon.length ? 'warn' : undefined} note={soon[0] ? `Next: ${soon[0].title}, ${day(soon[0].due_on)}` : 'Nothing due'} />
        <Stat label="Later" value={later.length} />
        <Stat label="Done in the last year" value={done.length} tone="good" />
      </div>
      {openDates.length === 0 && done.length === 0 ? (
        <div className="card"><EmptyState icon="clock" title="No key dates yet" line="Add the annual return, accounts filing and tax return for each company, and Get-ly reminds you before each one." action={canEdit ? { label: 'Add key date', onClick: () => setEditing('new') } : undefined} /></div>
      ) : (
        <>
          {section('Late', late, 'bad')}
          {section('Next 90 days', soon, 'warn')}
          {section('Later', later, 'muted')}
          {done.length > 0 && (
            <Card title="Done">
              <ul className={g.list}>{done.map((d) => <li key={d.id}><div className={g.grow}><strong>{d.title}</strong><span className="muted small">{d.entity || 'All companies'} · was due {day(d.due_on)}</span></div><Pill tone="good">Done {day(d.done_on)}</Pill></li>)}</ul>
            </Card>
          )}
        </>
      )}
      {editing && <DateForm date={editing === 'new' ? null : editing} data={data} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); reload(); }} />}
    </GovPage>
  );
}

function DateForm({ date, data, onClose, onSaved }: { date: KeyDate | null; data: Gov; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    title: date?.title || '', kind: date?.kind || 'annual_return', entity_id: date?.entity_id || data.entities[0]?.id || '', due_on: date?.due_on || '',
    repeats: date?.repeats || 'yearly', remind_days: String(date?.remind_days ?? 30), owner_id: date?.owner_id || data.people.find((p) => p.is_me)?.id || '', note: date?.note || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'save_key_date', { p_id: date?.id || null, p_data: form }); toast.success('Saved', { detail: `Reminder ${form.remind_days} days before.` }); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!date || !confirmDelete(date.title)) return;
    run(async () => { try { await rpc('grc', 'delete_record', { p_kind: 'key_date', p_id: date.id }); onSaved(); } catch (err: any) { setError(err.message); } });
  };
  return (
    <Modal title={date ? 'Edit key date' : 'Add key date'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>What is due<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="For example: Confirmation statement" /></label>
        <div className="form-grid">
          <label>Type<select value={form.kind} onChange={(e) => set('kind', e.target.value)}>{Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Company<select value={form.entity_id} onChange={(e) => set('entity_id', e.target.value)}><option value="">All companies</option>{data.entities.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></label>
          <label>Due<input required type="date" value={form.due_on} onChange={(e) => set('due_on', e.target.value)} /></label>
          <label>Repeats<select value={form.repeats} onChange={(e) => set('repeats', e.target.value)}><option value="yearly">Every year</option><option value="none">Once</option></select></label>
          <label>Remind<select value={form.remind_days} onChange={(e) => set('remind_days', e.target.value)}>{[0, 7, 14, 30, 45, 60, 90].map((d) => <option key={d} value={d}>{d === 0 ? 'On the day' : `${d} days before`}</option>)}</select></label>
          <PersonSelect people={data.people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
        </div>
        <label>Notes<textarea maxLength={1000} value={form.note} onChange={(e) => set('note', e.target.value)} /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {date && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
