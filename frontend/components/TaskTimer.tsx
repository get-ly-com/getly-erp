// Start/stop timer for project tasks (8650). One timer runs per person, kept on the server so it
// survives reloads and other devices. Stopping it logs the time as a draft entry on the task.
// TaskTimer sits in the task drawer; RunningTimer is the bar on the project page.
import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

const CHANGED = 'erpjoy:project-timer';
const TICK_MS = 1000;

type Timer = { task_id: string; task_title: string; project_id: string; project_name: string; started_at: string } | null;

const announce = () => window.dispatchEvent(new Event(CHANGED));

export function clock(seconds: number) {
  const s = Math.max(0, Math.floor(seconds));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  return `${h}:${String(m).padStart(2, '0')}:${String(s % 60).padStart(2, '0')}`;
}

// The caller's running timer, refreshed when any timer control changes it, with a ticking clock.
function useTimer() {
  const [timer, setTimer] = useState<Timer>(null);
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    let live = true;
    const load = () => api.get('/api/projects/timer')
      .then((data: any) => { if (live) setTimer(data?.timer || null); })
      .catch(() => { /* No access to projects: show no timer */ });
    load();
    window.addEventListener(CHANGED, load);
    return () => { live = false; window.removeEventListener(CHANGED, load); };
  }, []);
  useEffect(() => {
    if (!timer) return undefined;
    const tick = window.setInterval(() => setNow(Date.now()), TICK_MS);
    return () => window.clearInterval(tick);
  }, [timer]);
  const seconds = timer ? (now - Date.parse(timer.started_at)) / 1000 : 0;
  return { timer, seconds };
}

function useTimerActions(onLogged?: () => Promise<void> | void) {
  const { busy, run } = useSubmit();
  const done = async () => { announce(); await onLogged?.(); };
  const start = (taskId: string) => run(async () => {
    try {
      const data: any = await api.post('/api/projects/timer/start', { task_id: taskId });
      if (data?.stopped?.logged) toast.success('Previous timer stopped', { detail: `${data.stopped.hours} hours logged as a draft` });
      await done();
    } catch (err: any) {
      toast.error('Could not start the timer', { detail: err.message });
    }
  });
  const stop = (note?: string) => run(async () => {
    try {
      const data: any = await api.post('/api/projects/timer/stop', { note: note || '' });
      if (data?.logged) toast.success('Time logged', { detail: `${data.hours} hours, saved as a draft. Send your week for approval from Timesheet.` });
      else toast.success('Timer stopped', { detail: 'Under a minute, so nothing was logged.' });
      await done();
    } catch (err: any) {
      toast.error('Could not stop the timer', { detail: err.message });
    }
  });
  const discard = () => run(async () => {
    try {
      await api.delete('/api/projects/timer');
      toast.success('Timer discarded', { detail: 'No time was logged.' });
      await done();
    } catch (err: any) {
      toast.error('Could not discard the timer', { detail: err.message });
    }
  });
  return { busy, start, stop, discard };
}

export function TaskTimer({ taskId, editable, onLogged }: { taskId: string; editable: boolean; onLogged?: () => Promise<void> | void }) {
  const { timer, seconds } = useTimer();
  const { busy, start, stop, discard } = useTimerActions(onLogged);
  const [note, setNote] = useState('');
  if (!editable) return null;
  const mine = timer?.task_id === taskId;

  if (!mine) {
    return (
      <div style={{ display: 'flex', gap: 'var(--s-2)', alignItems: 'center', flexWrap: 'wrap' }}>
        <button type="button" disabled={busy} aria-busy={busy || undefined} onClick={() => start(taskId)}>
          <Icon name="clock" size={14} /> {busy ? 'Starting…' : 'Start timer'}
        </button>
        {timer && <span className="stat-label">Stops your timer on “{timer.task_title}” and logs it</span>}
      </div>
    );
  }
  return (
    <div style={{ display: 'grid', gap: 'var(--s-2)' }}>
      <div style={{ display: 'flex', gap: 'var(--s-2)', alignItems: 'center', flexWrap: 'wrap' }}>
        <span role="timer" aria-label="Time on this task" style={{ fontVariantNumeric: 'tabular-nums', fontWeight: 600 }}>● {clock(seconds)}</span>
        <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={() => { stop(note); setNote(''); }}>
          {busy ? 'Saving…' : 'Stop and log'}
        </button>
        <button type="button" className="ghost" disabled={busy} onClick={discard}>Discard</button>
      </div>
      <input aria-label="Note for this time" placeholder="What did you work on? (optional)" maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} />
    </div>
  );
}

// Bar on the project page while your timer runs, so you can stop it without opening the task.
export function RunningTimer({ onOpen, onLogged }: { onOpen?: (taskId: string) => void; onLogged?: () => Promise<void> | void }) {
  const { timer, seconds } = useTimer();
  const { busy, stop } = useTimerActions(onLogged);
  if (!timer) return null;
  return (
    <div className="card" role="status" style={{ display: 'flex', gap: 'var(--s-3)', alignItems: 'center', flexWrap: 'wrap', padding: 'var(--s-3)' }}>
      <span style={{ fontVariantNumeric: 'tabular-nums', fontWeight: 600 }}>● {clock(seconds)}</span>
      <span style={{ flex: 1, minWidth: 0 }}>
        Timer running on{' '}
        {onOpen ? <button type="button" className="link" onClick={() => onOpen(timer.task_id)}>{timer.task_title}</button> : <b>{timer.task_title}</b>}
        {' · '}{timer.project_name}
      </span>
      <button type="button" className="small always" disabled={busy} aria-busy={busy || undefined} onClick={() => stop()}>{busy ? 'Saving…' : 'Stop and log'}</button>
    </div>
  );
}
