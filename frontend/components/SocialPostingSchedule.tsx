// Weekly posting times for the social planner (migration 1617), plus the "Next free time" button
// on the post form. Both hide themselves until the migration is applied (their RPCs error).
import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

type Slot = { weekday: number; at_time: string };
type Schedule = { timezone: string; can_edit: boolean; slots: Slot[] };

// Monday first, as most people read a week; values match Postgres extract(dow) (0 = Sunday)
const DAYS: [number, string][] = [[1, 'Mon'], [2, 'Tue'], [3, 'Wed'], [4, 'Thu'], [5, 'Fri'], [6, 'Sat'], [0, 'Sun']];
const sortSlots = (list: Slot[]) =>
  [...list].sort((a, b) => ((a.weekday + 6) % 7) - ((b.weekday + 6) % 7) || a.at_time.localeCompare(b.at_time));

export default function PostingSchedule() {
  const [data, setData] = useState<Schedule | null>(null);
  const [hidden, setHidden] = useState(false);
  const [slots, setSlots] = useState<Slot[]>([]);
  const [time, setTime] = useState('09:00');
  const [days, setDays] = useState<number[]>([1, 2, 3, 4, 5]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  const load = async () => {
    try {
      const result = await rpc<Schedule>('social', 'queue_slots_list');
      setData(result);
      setSlots(sortSlots(result.slots || []));
    } catch {
      setHidden(true);
    }
  };
  useEffect(() => { load(); }, []);

  if (hidden || !data) return null;

  const key = (s: Slot) => `${s.weekday}-${s.at_time}`;
  const saved = new Set(data.slots.map(key));
  const changed = slots.length !== saved.size || slots.some((s) => !saved.has(key(s)));

  const add = () => {
    if (!/^\d{2}:\d{2}$/.test(time) || !days.length) return;
    const have = new Set(slots.map(key));
    setSlots(sortSlots([...slots, ...days.map((weekday) => ({ weekday, at_time: time })).filter((s) => !have.has(key(s)))]));
  };
  const remove = (slot: Slot) => setSlots(slots.filter((s) => key(s) !== key(slot)));
  const toggleDay = (day: number) => setDays(days.includes(day) ? days.filter((d) => d !== day) : [...days, day]);

  const save = async () => {
    setBusy(true);
    setError('');
    try {
      const result = await rpc<Schedule>('social', 'queue_slots_save', { p_slots: slots });
      setData(result);
      setSlots(sortSlots(result.slots || []));
      toast.success('Posting schedule saved');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="card">
      <h2>Posting schedule</h2>
      <p className="muted">
        The times your company likes to post each week, in {data.timezone} time. When you write a post, “Next free time” picks
        the next of these times that no other post is set for.
      </p>
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(110px, 1fr))', gap: 8, marginTop: 12 }}>
        {DAYS.map(([day, label]) => {
          const list = slots.filter((s) => s.weekday === day);
          return (
            <div key={day}>
              <strong>{label}</strong>
              {list.length ? (
                <ul style={{ listStyle: 'none', padding: 0, margin: '4px 0 0' }}>
                  {list.map((slot) => (
                    <li key={key(slot)}>
                      {slot.at_time}
                      {data.can_edit && (
                        <button type="button" className="link" aria-label={`Remove ${label} ${slot.at_time}`} onClick={() => remove(slot)} style={{ marginLeft: 6 }}>Remove</button>
                      )}
                    </li>
                  ))}
                </ul>
              ) : <p className="muted" style={{ margin: '4px 0 0' }}>No times</p>}
            </div>
          );
        })}
      </div>
      {data.can_edit ? (
        <>
          <div style={{ display: 'flex', flexWrap: 'wrap', gap: 12, alignItems: 'flex-end', marginTop: 16 }}>
            <label style={{ maxWidth: 140 }}>Time<input type="time" value={time} onChange={(e) => setTime(e.target.value)} /></label>
            <fieldset style={{ border: 0, padding: 0, margin: 0, display: 'flex', flexWrap: 'wrap', gap: 8 }}>
              <legend className="muted">On</legend>
              {DAYS.map(([day, label]) => (
                <label key={day} className="check"><input type="checkbox" checked={days.includes(day)} onChange={() => toggleDay(day)} />{label}</label>
              ))}
            </fieldset>
            <button type="button" onClick={add} disabled={!days.length || !time}>Add time</button>
          </div>
          {error && <ErrorNotice message={error} />}
          <div className="form-actions">
            <button type="button" className="primary" disabled={busy || !changed} aria-busy={busy || undefined} onClick={save}>
              {busy ? 'Saving…' : changed ? 'Save schedule' : 'Saved'}
            </button>
          </div>
        </>
      ) : (
        <p className="muted">Only owners and admins can change the posting schedule.</p>
      )}
    </div>
  );
}

// Fills the post form's date with the next free schedule time. Shows nothing when there is no schedule yet.
export function NextSlotButton({ postId, onPick }: { postId?: string; onPick: (iso: string) => void }) {
  const [ready, setReady] = useState(false);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    rpc<Schedule>('social', 'queue_slots_list')
      .then((result) => setReady((result.slots || []).length > 0))
      .catch(() => setReady(false));
  }, []);

  if (!ready) return null;

  const pick = async () => {
    setBusy(true);
    try {
      const result = await rpc<{ at: string | null }>('social', 'queue_next_slot', { p_post: postId || null });
      if (result.at) onPick(result.at);
      else toast.error('Every schedule time in the next 8 weeks already has a post. Add more times in Settings.');
    } catch (err: any) {
      toast.error(err.message);
    } finally {
      setBusy(false);
    }
  };

  return (
    <button type="button" className="link" onClick={pick} disabled={busy} aria-busy={busy || undefined}>
      {busy ? 'Finding…' : 'Next free time'}
    </button>
  );
}
