import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/core.module.css';

// Agenda for one meeting (topic, minutes, what was decided), plus what carries over from the last
// meeting with the same contacts or the same title: its decisions and the actions still open.
// Rules only. Shows nothing if the agenda functions aren't there yet.

type Item = { id?: string; title: string; minutes: string; outcome: string };
type Carried = { id: string; title: string; due_on: string | null; contact: string | null; meeting: string; meeting_at: string };
type Prep = {
  can_edit: boolean; duration_minutes: number;
  agenda: { id: string; title: string; minutes: number | null; outcome: string | null }[];
  previous: null | { id: string; title: string; starts_at: string; notes: string | null; decisions: { title: string; outcome: string }[] };
  carried: Carried[];
};

const shortDate = (d: string) => new Date(d).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
const today = () => new Date().toISOString().slice(0, 10);

export default function MeetingAgenda({ meetingId }: { meetingId: string }) {
  const [prep, setPrep] = useState<Prep | null>(null);
  const [hidden, setHidden] = useState(false);
  const [items, setItems] = useState<Item[]>([]);
  const [dirty, setDirty] = useState(false);
  const [doneIds, setDoneIds] = useState<string[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = () => rpc<Prep>('scheduler', 'meeting_prep', { p_meeting: meetingId })
    .then((p) => {
      setPrep(p);
      setItems((p.agenda || []).map((a) => ({ id: a.id, title: a.title, minutes: a.minutes ? String(a.minutes) : '', outcome: a.outcome || '' })));
      setDirty(false);
    })
    .catch(() => setHidden(true));
  useEffect(() => { load(); }, [meetingId]);

  if (hidden || !prep) return null;

  const update = (index: number, patch: Partial<Item>) => { setItems((list) => list.map((it, i) => (i === index ? { ...it, ...patch } : it))); setDirty(true); };
  const total = items.reduce((sum, it) => sum + (Number(it.minutes) || 0), 0);
  const over = total > prep.duration_minutes;

  const save = () => run(async () => {
    setError('');
    try {
      const out = await rpc<{ items: number }>('scheduler', 'save_meeting_agenda', {
        p_meeting: meetingId,
        p_items: items.filter((it) => it.title.trim()).map((it) => ({ id: it.id || null, title: it.title, minutes: it.minutes || null, outcome: it.outcome }))
      });
      toast.success('Agenda saved', { detail: `${out.items} ${out.items === 1 ? 'item' : 'items'}` });
      await load();
    } catch (err: any) { setError(err.message); }
  });

  const markDone = async (a: Carried) => {
    try {
      await rpc('scheduler', 'set_meeting_action_done', { p_action: a.id, p_done: true });
      setDoneIds((ids) => [...ids, a.id]);
      toast.success('Marked done', { detail: a.title });
    } catch (err: any) { toast.error('Couldn’t update that action', { detail: err.message }); }
  };

  const carried = prep.carried.filter((a) => !doneIds.includes(a.id));
  const prev = prep.previous;

  return (
    <section className="stack" aria-label="Agenda" style={{ marginBottom: 16 }}>
      {(prev || carried.length > 0) && (
        <div className="card stack" style={{ gap: 8 }}>
          <strong>From last time</strong>
          {prev && (
            <p className="muted small" style={{ margin: 0 }}>
              {prev.title} on {shortDate(prev.starts_at)}{prev.notes ? `: ${prev.notes.length > 240 ? `${prev.notes.slice(0, 240)}…` : prev.notes}` : ''}
            </p>
          )}
          {prev && prev.decisions.length > 0 && (
            <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
              {prev.decisions.map((d, i) => <li key={i}><strong>{d.title}:</strong> {d.outcome}</li>)}
            </ul>
          )}
          {carried.length > 0 && (
            <>
              <span className="small">Still open ({carried.length})</span>
              <ul style={{ listStyle: 'none', padding: 0, margin: 0 }} className="stack">
                {carried.map((a) => {
                  const late = a.due_on && a.due_on < today();
                  return (
                    <li key={a.id} className={styles.actions} style={{ justifyContent: 'space-between' }}>
                      <span className="small" style={{ overflowWrap: 'anywhere' }}>
                        {a.title}
                        <span className="muted"> · from {a.meeting} on {shortDate(a.meeting_at)}{a.contact ? ` · ${a.contact}` : ''}</span>
                        {a.due_on && <span className={`badge ${late ? 'overdue' : 'draft'}`} style={{ marginLeft: 6 }}>{late ? 'Overdue' : 'Due'} {shortDate(`${a.due_on}T00:00:00`)}</span>}
                      </span>
                      {prep.can_edit && <button type="button" className="small ghost" onClick={() => markDone(a)} aria-label={`Mark done: ${a.title}`}>Mark done</button>}
                    </li>
                  );
                })}
              </ul>
            </>
          )}
        </div>
      )}

      <div>
        <strong>Agenda</strong>
        <p className="muted small" style={{ margin: 0 }}>
          {items.length === 0 ? 'Add the topics to cover. Note what was decided on each, and it shows at the next meeting with the same people.'
            : `${total ? `${total} of ${prep.duration_minutes} minutes planned` : `${items.length} ${items.length === 1 ? 'topic' : 'topics'}`}${over ? ' · longer than the meeting' : ''}`}
        </p>
      </div>
      {error && <p className="error">{error}</p>}
      {items.length > 0 && (
        <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 8 }}>
          {items.map((it, index) => (
            <li key={it.id || `new-${index}`} style={{ display: 'flex', flexWrap: 'wrap', gap: 8, alignItems: 'center' }}>
              <input aria-label="Topic" placeholder="Topic" style={{ flex: '2 1 180px', minWidth: 0 }} maxLength={200} value={it.title} disabled={!prep.can_edit} onChange={(e) => update(index, { title: e.target.value })} />
              <input aria-label="Minutes" type="number" min={1} max={480} placeholder="Min" style={{ width: 72 }} value={it.minutes} disabled={!prep.can_edit} onChange={(e) => update(index, { minutes: e.target.value })} />
              <input aria-label="What was decided" placeholder="What was decided" style={{ flex: '2 1 180px', minWidth: 0 }} maxLength={1000} value={it.outcome} disabled={!prep.can_edit} onChange={(e) => update(index, { outcome: e.target.value })} />
              {prep.can_edit && <button type="button" className="ghost small" aria-label="Remove topic" onClick={() => { setItems((list) => list.filter((_, i) => i !== index)); setDirty(true); }}>Remove</button>}
            </li>
          ))}
        </ul>
      )}
      {prep.can_edit && (
        <div className={styles.actions}>
          <button type="button" className="small" disabled={items.length >= 30} onClick={() => { setItems((list) => [...list, { title: '', minutes: '', outcome: '' }]); setDirty(true); }}>Add topic</button>
          {dirty && <button type="button" className="small primary" disabled={busy} aria-busy={busy || undefined} onClick={save}>{busy ? 'Saving…' : 'Save agenda'}</button>}
        </div>
      )}
    </section>
  );
}
