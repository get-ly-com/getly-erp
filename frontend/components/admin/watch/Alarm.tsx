import { useMyRole } from '@/components/admin/RoleArea';
import { useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { Banner, Section, errorText } from '@/components/admin/AdminKit';
import AlarmSettings from '@/components/admin/watch/AlarmSettings';
import { Robot, RobotStep, STEP_LABEL, howLong, robotHeadline, seconds, watchApi } from '@/lib/platformWatch';
import useSubmit from '@/lib/useSubmit';

const LOOK_AGAIN_MS = { running: 15_000, resting: 60_000 };

// Problems > Alarm. A robot uses ErpJoy like a customer every few minutes; this shows what it found.
export default function Alarm() {
  const [robot, setRobot] = useState<Robot | null>(null);
  const [error, setError] = useState('');
  const [settings, setSettings] = useState(false);
  const owner = useMyRole().role === 'owner';
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setRobot(await watchApi.robot()); setError(''); } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    if (!robot?.set_up) return undefined;
    const timer = setInterval(() => { if (!document.hidden) load(); }, robot.running ? LOOK_AGAIN_MS.running : LOOK_AGAIN_MS.resting);
    return () => clearInterval(timer);
  }, [load, robot?.set_up, robot?.running]);

  const act = (work: () => Promise<Robot>, text: string) => run(async () => {
    try { setRobot(await work()); toast.success(text); } catch (err) { toast.error(errorText(err)); }
  });

  if (!robot) return error ? <ErrorNotice title="We couldn’t load the alarm" message={error} onRetry={load} /> : <SkeletonTable rows={6} />;
  if (!robot.set_up) return (
    <EmptyState icon="bell" title="The alarm isn’t set up yet"
      line="A robot opens ErpJoy, signs in, makes an invoice, removes it and signs out. It works in its own test company and never sees a customer’s data. If a step fails twice in a row, the owners and technical admins get a message and an email."
      action={owner ? { label: busy ? 'Setting up' : 'Switch on the alarm', onClick: () => act(watchApi.robotSetup, 'The alarm is on. The first check takes about five minutes.') } : undefined} />
  );

  const head = robotHeadline(robot);
  return (
    <div className="stack">
      {error && <Banner tone="danger">We couldn’t refresh this page: {error}. What you see may be old.</Banner>}
      <Banner tone={head.tone}>{head.text}</Banner>
      <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8 }}>
        <button type="button" className="primary" disabled={busy || robot.running} onClick={() => act(watchApi.robotRun, 'A check starts within a minute')}>{robot.running ? 'Checking now' : 'Check now'}</button>
        <button type="button" onClick={() => setSettings(true)}>Settings</button>
      </div>
      <Section title="What it checks" line={robot.is_on ? `Every ${robot.every_minutes} minutes. The robot can’t report that the whole database is down, because it runs there.` : 'Switched off. Turn it on under Settings.'}>
        <Steps steps={robot.steps} />
      </Section>
      <Section title="Past problems">
        <PastProblems robot={robot} />
      </Section>
      {settings && <AlarmSettings robot={robot} onClose={() => setSettings(false)} onSaved={(next, text) => { setRobot(next); setSettings(false); toast.success(text); }} />}
    </div>
  );
}

function Steps({ steps }: { steps: RobotStep[] }) {
  return (
    <div className="table-wrap">
      <table className="table">
        <thead><tr><th scope="col">Step</th><th scope="col">Last check</th><th scope="col">Took</th><th scope="col">Last 24 hours</th></tr></thead>
        <tbody>
          {steps.map((s) => (
            <tr key={s.step}>
              <td style={{ fontWeight: 600 }}>{s.name}</td>
              <td style={{ whiteSpace: 'normal' }}>
                {s.last ? <span className={`badge ${STEP_LABEL[s.last.state].badge}`}>{STEP_LABEL[s.last.state].text}</span> : <span className="muted">Not yet</span>}
                {s.last?.detail && <span className="small" style={{ display: 'block' }}>{s.last.detail}</span>}
              </td>
              <td>{seconds(s.last?.ms)}</td>
              <td>{s.day.ok + s.day.failed === 0 ? '—' : `${s.day.ok} worked, ${s.day.failed} failed`}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function PastProblems({ robot }: { robot: Robot }) {
  if (!robot.alerts.length) return <p className="muted small" style={{ margin: 0 }}>None so far. A problem is listed here once a step fails twice in a row.</p>;
  return (
    <div className="table-wrap">
      <table className="table">
        <thead><tr><th scope="col">What stopped working</th><th scope="col">Started</th><th scope="col">Lasted</th><th scope="col">What came back</th></tr></thead>
        <tbody>
          {robot.alerts.map((x) => (
            <tr key={x.id}>
              <td style={{ fontWeight: 600 }}>{x.name} {!x.closed_at && <span className="badge rejected">Now</span>}</td>
              <td>{new Date(x.opened_at).toLocaleString()}</td>
              <td>{howLong(x.opened_at, x.closed_at)}{!x.closed_at && ' so far'}</td>
              <td style={{ whiteSpace: 'normal', minWidth: 180 }}>{x.detail || 'No answer'}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
