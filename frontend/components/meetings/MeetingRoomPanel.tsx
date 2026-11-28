import { useEffect, useMemo, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/meetingRoom.module.css';

// The side panel members see during a Getly Meetings call. Rules only, no AI:
//  - the agenda from meeting_prep, one topic at a time with its own timer (planned minutes, a gentle
//    "2 min left on this topic", then Next topic)
//  - the overall clock against the planned end, with a wrap-up prompt 5 minutes before
//  - "From last time": decisions and open actions from the last meeting with the same people or title
//  - decisions written here save with save_meeting_agenda; actions go through save_meeting_outcome,
//    so an action with a contact becomes a CRM task as it does in Notes and actions.
// The topic timer is kept in this browser only. If the agenda functions are missing, the panel hides.

type Item = { id?: string; title: string; minutes: number | null; outcome: string };
type Carried = { id: string; title: string; due_on: string | null; contact: string | null; meeting: string; meeting_at: string };
type Prep = {
  can_edit: boolean; duration_minutes: number;
  agenda: { id: string; title: string; minutes: number | null; outcome: string | null }[];
  previous: null | { id: string; title: string; starts_at: string; notes: string | null; decisions: { title: string; outcome: string }[] };
  carried: Carried[];
};
export type RoomInfo = {
  title: string; starts_at: string; ends_at: string; duration_minutes: number; can_manage: boolean;
  contacts: { id: string; name: string }[];
};

const mmss = (ms: number) => {
  const total = Math.max(0, Math.round(Math.abs(ms) / 1000));
  return `${Math.floor(total / 60)}:${String(total % 60).padStart(2, '0')}`;
};
const minutesWord = (n: number) => `${n} ${n === 1 ? 'minute' : 'minutes'}`;
const shortDate = (d: string) => new Date(d).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
const clockTime = (d: string) => new Date(d).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' });

type TimerState = { index: number; startedAt: number | null };
const timerKey = (id: string) => `getly-meeting-timer:${id}`;
const readTimer = (id: string): TimerState => {
  try {
    const raw = window.sessionStorage.getItem(timerKey(id));
    const v = raw ? JSON.parse(raw) : null;
    if (v && Number.isInteger(v.index)) return { index: v.index, startedAt: typeof v.startedAt === 'number' ? v.startedAt : null };
  } catch { /* the timer then starts fresh */ }
  return { index: 0, startedAt: null };
};
const saveTimer = (id: string, t: TimerState) => { try { window.sessionStorage.setItem(timerKey(id), JSON.stringify(t)); } catch { /* fine */ } };

export default function MeetingRoomPanel({ meetingId, room }: { meetingId: string; room: RoomInfo }) {
  const [prep, setPrep] = useState<Prep | null>(null);
  const [hidden, setHidden] = useState(false);
  const [items, setItems] = useState<Item[]>([]);
  const [dirty, setDirty] = useState(false);
  const [doneIds, setDoneIds] = useState<string[]>([]);
  const [timer, setTimer] = useState<TimerState>({ index: 0, startedAt: null });
  const [now, setNow] = useState(() => Date.now());
  const [newTopic, setNewTopic] = useState('');
  const [action, setAction] = useState({ title: '', due_on: '', contact_id: room.contacts.length === 1 ? room.contacts[0].id : '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = () => rpc<Prep>('scheduler', 'meeting_prep', { p_meeting: meetingId })
    .then((p) => {
      setPrep(p);
      setItems((p.agenda || []).map((a) => ({ id: a.id, title: a.title, minutes: a.minutes, outcome: a.outcome || '' })));
      setDirty(false);
    })
    .catch(() => setHidden(true));

  useEffect(() => { load(); setTimer(readTimer(meetingId)); }, [meetingId]);
  useEffect(() => { const t = setInterval(() => setNow(Date.now()), 1000); return () => clearInterval(t); }, []);

  const setAndSave = (t: TimerState) => { setTimer(t); saveTimer(meetingId, t); };

  // Overall clock against the planned end
  const end = useMemo(() => new Date(room.ends_at).getTime(), [room.ends_at]);
  const left = end - now;
  const leftMin = Math.ceil(left / 60000);

  if (hidden || !prep) {
    return (
      <aside className={s.side} aria-label="Meeting panel">
        <Clock left={left} leftMin={leftMin} endsAt={room.ends_at} />
      </aside>
    );
  }

  const current = items[timer.index];
  const elapsed = timer.startedAt ? now - timer.startedAt : 0;
  const planned = current?.minutes ? current.minutes * 60000 : 0;
  const topicLeft = planned - elapsed;

  const saveAgenda = (list = items) => run(async () => {
    setError('');
    try {
      await rpc('scheduler', 'save_meeting_agenda', {
        p_meeting: meetingId,
        p_items: list.filter((it) => it.title.trim()).map((it) => ({ id: it.id || null, title: it.title, minutes: it.minutes || null, outcome: it.outcome }))
      });
      toast.success('Saved', { detail: 'Decisions show at the next meeting with the same people.' });
      await load();
    } catch (err: any) { setError(err.message); }
  });

  const addTopic = () => {
    const title = newTopic.trim();
    if (!title) return;
    const list = [...items, { title, minutes: null, outcome: '' }];
    setItems(list);
    setNewTopic('');
    saveAgenda(list);
  };

  const next = () => {
    if (timer.index >= items.length - 1) { setAndSave({ index: items.length, startedAt: null }); return; }
    setAndSave({ index: timer.index + 1, startedAt: Date.now() });
  };

  // Adds one action through the same flow as Notes and actions (the whole list is saved back)
  const addAction = () => run(async () => {
    setError('');
    if (!action.title.trim()) return;
    try {
      const data = await rpc<any>('scheduler', 'list_meeting_actions', { p_meeting: meetingId });
      const existing = (data?.actions || []).map((a: any) => ({ id: a.id, title: a.title, due_on: a.due_on || null, contact_id: a.contact_id || null, done: !!a.done_at }));
      const result = await rpc<{ tasks_created: number }>('scheduler', 'save_meeting_outcome', {
        p_meeting: meetingId, p_notes: data?.notes || '',
        p_actions: [...existing, { id: null, title: action.title.trim(), due_on: action.due_on || null, contact_id: action.contact_id || null, done: false }]
      });
      toast.success('Action added', { detail: result.tasks_created ? 'Also added as a task on the contact’s CRM record.' : undefined });
      setAction({ title: '', due_on: '', contact_id: room.contacts.length === 1 ? room.contacts[0].id : '' });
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
  const canEdit = prep.can_edit;

  return (
    <aside className={s.side} aria-label="Meeting panel">
      <Clock left={left} leftMin={leftMin} endsAt={room.ends_at} />
      {error && <p className="error" role="alert">{error}</p>}

      <section className="stack" aria-label="Agenda" style={{ gap: 8 }}>
        <strong>Agenda</strong>
        {items.length === 0 && <p className="muted small" style={{ margin: 0 }}>No agenda yet. {canEdit ? 'Add a topic to keep the call on track.' : ''}</p>}
        {items.length > 0 && timer.index >= items.length && <p className="muted small" style={{ margin: 0 }}>All topics covered.</p>}
        <ol className={s.list}>
          {items.map((it, i) => {
            const isNow = i === timer.index;
            return (
              <li key={it.id || `new-${i}`} className={`${s.topic} ${isNow ? s.topicNow : ''} ${i < timer.index ? s.topicDone : ''}`} aria-current={isNow ? 'step' : undefined}>
                <div className={s.topicHead}>
                  <span style={{ overflowWrap: 'anywhere' }}>{i + 1}. {it.title}</span>
                  <span className={`${s.timer} muted small`}>
                    {isNow && timer.startedAt
                      ? (planned ? (topicLeft >= 0 ? `${mmss(topicLeft)} left` : `${mmss(topicLeft)} over`) : mmss(elapsed))
                      : it.minutes ? `${it.minutes} min` : ''}
                  </span>
                </div>
                {isNow && timer.startedAt && planned > 0 && topicLeft <= 120000 && topicLeft > 0 && (
                  <span className={`${s.wrap} small`} role="status">{Math.ceil(topicLeft / 60000)} min left on this topic</span>
                )}
                {isNow && timer.startedAt && planned > 0 && topicLeft <= 0 && (
                  <span className={`${s.wrap} small`} role="status">Time is up on this topic. Note the decision, then move on.</span>
                )}
                {(isNow || it.outcome) && (
                  <input aria-label={`What was decided on ${it.title}`} placeholder="What was decided" maxLength={1000} value={it.outcome} disabled={!canEdit}
                    onChange={(e) => { const v = e.target.value; setItems((list) => list.map((x, j) => (j === i ? { ...x, outcome: v } : x))); setDirty(true); }} />
                )}
                {isNow && (
                  <div className={s.row}>
                    {!timer.startedAt
                      ? <button type="button" className="small primary" onClick={() => setAndSave({ index: i, startedAt: Date.now() })}>Start this topic</button>
                      : <button type="button" className="small primary" onClick={next}>{i >= items.length - 1 ? 'Finish agenda' : 'Next topic'}</button>}
                  </div>
                )}
                {!isNow && i > timer.index && (
                  <button type="button" className="small ghost" onClick={() => setAndSave({ index: i, startedAt: Date.now() })}>Go to this topic</button>
                )}
              </li>
            );
          })}
        </ol>
        {canEdit && (
          <div className={s.row}>
            <input aria-label="New topic" placeholder="Add a topic" maxLength={200} value={newTopic} style={{ flex: '1 1 160px', minWidth: 0 }}
              onChange={(e) => setNewTopic(e.target.value)} onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); addTopic(); } }} />
            <button type="button" className="small" disabled={busy || !newTopic.trim() || items.length >= 30} onClick={addTopic}>Add</button>
          </div>
        )}
        {canEdit && dirty && <button type="button" className="small primary" disabled={busy} aria-busy={busy || undefined} onClick={() => saveAgenda()}>{busy ? 'Saving…' : 'Save decisions'}</button>}
      </section>

      {canEdit && (
        <section className="stack" aria-label="Add an action" style={{ gap: 8 }}>
          <strong>Add an action</strong>
          <input aria-label="Action" placeholder="Send the revised quote" maxLength={200} value={action.title} onChange={(e) => setAction({ ...action, title: e.target.value })} />
          <div className={s.row}>
            <input type="date" aria-label="Due" value={action.due_on} onChange={(e) => setAction({ ...action, due_on: e.target.value })} style={{ flex: '1 1 120px' }} />
            {room.contacts.length > 0 && (
              <select aria-label="Contact" value={action.contact_id} onChange={(e) => setAction({ ...action, contact_id: e.target.value })} style={{ flex: '1 1 120px' }}>
                <option value="">No contact</option>
                {room.contacts.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            )}
          </div>
          <button type="button" className="small" disabled={busy || !action.title.trim()} onClick={addAction}>Add action</button>
          <p className="muted small" style={{ margin: 0 }}>An action with a contact becomes a task on their CRM record.</p>
        </section>
      )}

      {(prev || carried.length > 0) && (
        <section className="stack" aria-label="From last time" style={{ gap: 8 }}>
          <strong>From last time</strong>
          {prev && <p className="muted small" style={{ margin: 0 }}>{prev.title} on {shortDate(prev.starts_at)}</p>}
          {prev && prev.decisions.length > 0 && (
            <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
              {prev.decisions.map((d, i) => <li key={i}><strong>{d.title}:</strong> {d.outcome}</li>)}
            </ul>
          )}
          {carried.length > 0 && (
            <ul className={s.list}>
              {carried.map((a) => (
                <li key={a.id} className={s.row} style={{ justifyContent: 'space-between' }}>
                  <span className="small" style={{ overflowWrap: 'anywhere', flex: '1 1 160px' }}>
                    {a.title}{a.contact ? <span className="muted"> · {a.contact}</span> : null}
                    {a.due_on && <span className="muted"> · due {shortDate(`${a.due_on}T00:00:00`)}</span>}
                  </span>
                  {canEdit && <button type="button" className="small ghost" onClick={() => markDone(a)} aria-label={`Mark done: ${a.title}`}>Done</button>}
                </li>
              ))}
            </ul>
          )}
        </section>
      )}
      <p className="muted small" style={{ margin: 0 }}>Planned to end at {clockTime(room.ends_at)} ({minutesWord(room.duration_minutes)}).</p>
    </aside>
  );
}

function Clock({ left, leftMin, endsAt }: { left: number; leftMin: number; endsAt: string }) {
  return (
    <section className={s.clock} aria-label="Time left">
      <span className="muted small">{left >= 0 ? `Time left (ends ${clockTime(endsAt)})` : 'Past the planned end'}</span>
      <span className={s.clockBig}>{left >= 0 ? mmss(left) : `+${mmss(left)}`}</span>
      {left >= 0 && leftMin <= 5 && (
        <span className={`${s.wrap} small`} role="status">{minutesWord(Math.max(1, leftMin))} left. Time to wrap up: agree the actions and who does what.</span>
      )}
      {left < 0 && <span className={`${s.wrap} ${s.over} small`} role="status">Running {minutesWord(Math.ceil(-left / 60000))} over.</span>}
    </section>
  );
}
