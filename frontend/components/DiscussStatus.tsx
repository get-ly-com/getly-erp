import { useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { Person } from '@/components/DiscussParts';
import { rpc } from '@/lib/db';
import s from '@/styles/discuss.module.css';

// Custom status ("In a meeting", "Off sick") and pausing alerts, in one place.

const endOfDay = () => { const d = new Date(); d.setHours(23, 59, 0, 0); return d.toISOString(); };
const endOfWeek = () => { const d = new Date(); d.setDate(d.getDate() + ((7 - d.getDay()) % 7)); d.setHours(23, 59, 0, 0); return d.toISOString(); };
const inMinutes = (n: number) => new Date(Date.now() + n * 60_000).toISOString();

const PRESETS = [
  { emoji: '📅', text: 'In a meeting', clear: '60' },
  { emoji: '🚌', text: 'Commuting', clear: '30' },
  { emoji: '🤒', text: 'Off sick', clear: 'today' },
  { emoji: '🌴', text: 'On holiday', clear: 'none' },
  { emoji: '🏠', text: 'Working remotely', clear: 'today' },
  { emoji: '🎯', text: 'Focusing', clear: '120' }
];
const EMOJIS = ['💬', '📅', '🚌', '🤒', '🌴', '🏠', '🎯', '🍽️', '✈️', '🎉'];

const CLEAR = [
  { value: 'none', label: 'Don’t clear' },
  { value: '30', label: 'In 30 minutes' },
  { value: '60', label: 'In 1 hour' },
  { value: '120', label: 'In 2 hours' },
  { value: '240', label: 'In 4 hours' },
  { value: 'today', label: 'At the end of today' },
  { value: 'week', label: 'At the end of this week' }
];
const clearAt = (v: string) => (v === 'none' ? null : v === 'today' ? endOfDay() : v === 'week' ? endOfWeek() : inMinutes(Number(v)));

const PAUSE = [
  { value: '', label: 'Keep alerts on' },
  { value: '30', label: 'Pause for 30 minutes' },
  { value: '60', label: 'Pause for 1 hour' },
  { value: '120', label: 'Pause for 2 hours' },
  { value: 'tomorrow', label: 'Pause until tomorrow at 9:00' },
  { value: 'off', label: 'Turn alerts back on now' }
];
const pauseMinutes = (v: string) => {
  if (v === 'off') return 0;
  if (v === 'tomorrow') { const d = new Date(); d.setDate(d.getDate() + 1); d.setHours(9, 0, 0, 0); return Math.round((d.getTime() - Date.now()) / 60_000); }
  return Number(v);
};

export function StatusBadge({ person }: { person?: Person }) {
  if (!person?.status_emoji && !person?.status_text) return null;
  const label = [person.status_emoji, person.status_text].filter(Boolean).join(' ');
  return <span className={s.statusEmoji} title={label} aria-label={`Status: ${label}`}>{person.status_emoji || '💬'}</span>;
}

export default function StatusButton({ me, onChanged }: { me?: Person; onChanged: () => void }) {
  const [open, setOpen] = useState(false);
  const [emoji, setEmoji] = useState('');
  const [text, setText] = useState('');
  const [clear, setClear] = useState('none');
  const [pause, setPause] = useState('');
  const [busy, setBusy] = useState(false);

  const start = () => {
    setEmoji(me?.status_emoji || '');
    setText(me?.status_text || '');
    setClear('none');
    setPause('');
    setOpen(true);
  };

  const save = async (empty = false) => {
    setBusy(true);
    try {
      await rpc('discuss', 'set_status', empty
        ? { p_text: null, p_emoji: null, p_until: null }
        : { p_text: text, p_emoji: emoji || (text ? '💬' : null), p_until: clearAt(clear) });
      if (pause) {
        await rpc('discuss', 'set_dnd', {
          p_from: null, p_to: null, p_tz: Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC', p_minutes: pauseMinutes(pause)
        });
      }
      toast.success(empty ? 'Status cleared' : 'Status saved');
      setOpen(false);
      onChanged();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  const current = me?.status_text || me?.status_emoji;
  return (
    <>
      <button type="button" className="ghost small" onClick={start} aria-label={current ? `Your status: ${me?.status_text || ''}. Change it` : 'Set a status'}>
        <span aria-hidden="true">{me?.status_emoji || '🙂'}</span> {current ? (me?.status_text || 'Status set') : 'Set a status'}
        {me?.dnd && <span className="muted"> · Alerts paused</span>}
      </button>
      {open && (
        <Modal title="Your status" onClose={() => setOpen(false)}>
          <div style={{ display: 'grid', gap: 14 }}>
            <div style={{ display: 'flex', gap: 8 }}>
              <select aria-label="Emoji" value={emoji} onChange={(e) => setEmoji(e.target.value)} style={{ width: 70 }}>
                <option value="">🙂</option>
                {EMOJIS.map((e) => <option key={e} value={e}>{e}</option>)}
              </select>
              <input aria-label="What’s your status?" placeholder="What’s your status?" maxLength={100} value={text}
                onChange={(e) => setText(e.target.value)} style={{ flex: 1 }} />
            </div>
            <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
              {PRESETS.map((p) => (
                <button key={p.text} type="button" className="small ghost" onClick={() => { setEmoji(p.emoji); setText(p.text); setClear(p.clear); }}>
                  {p.emoji} {p.text}
                </button>
              ))}
            </div>
            <label>Clear it
              <select value={clear} onChange={(e) => setClear(e.target.value)}>
                {CLEAR.map((c) => <option key={c.value} value={c.value}>{c.label}</option>)}
              </select>
            </label>
            <label>Alerts
              <select value={pause} onChange={(e) => setPause(e.target.value)}>
                {PAUSE.filter((p) => p.value !== 'off' || me?.dnd).map((p) => <option key={p.value} value={p.value}>{p.label}</option>)}
              </select>
              <small className="muted">While alerts are paused you won’t get chat alerts or emails. Messages still arrive.</small>
            </label>
            <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8 }}>
              {current ? <button type="button" className="ghost" disabled={busy} onClick={() => save(true)}>Clear status</button> : <span />}
              <button type="button" className="primary" disabled={busy || (!text.trim() && !emoji && !pause)} onClick={() => save()}>Save</button>
            </div>
          </div>
        </Modal>
      )}
    </>
  );
}
