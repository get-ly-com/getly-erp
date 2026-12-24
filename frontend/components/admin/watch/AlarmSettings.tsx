import { FormEvent, useState } from 'react';
import Modal from '@/components/Modal';
import { errorText } from '@/components/admin/AdminKit';
import { TextField } from '@/components/admin/FormFields';
import { OwnerOnly } from '@/components/admin/RoleArea';
import { Robot, everyProblem, watchApi } from '@/lib/platformWatch';
import useSubmit from '@/lib/useSubmit';

export default function AlarmSettings({ robot, onSaved, onClose }: { robot: Robot; onSaved: (next: Robot, text: string) => void; onClose: () => void }) {
  const [on, setOn] = useState(robot.is_on);
  const [email, setEmail] = useState(robot.email_alerts);
  const [every, setEvery] = useState(String(robot.every_minutes));
  const [problem, setProblem] = useState('');
  const [failed, setFailed] = useState('');
  const { busy, run } = useSubmit();

  const send = (work: () => Promise<Robot>, text: string) => run(async () => {
    setFailed('');
    try { onSaved(await work(), text); } catch (err) { setFailed(errorText(err)); }
  });
  const save = (event: FormEvent) => {
    event.preventDefault();
    const found = everyProblem(every);
    setProblem(found || '');
    if (found) { document.getElementById('alarm-every')?.focus(); return; }
    send(() => watchApi.robotSave(on, Number(every), email), 'Settings saved');
  };

  return (
    <Modal title="Alarm settings" onClose={onClose}>
      <form onSubmit={save} noValidate>
        <div className="stack">
          <Check label="The alarm is on" checked={on} onChange={setOn} />
          <TextField id="alarm-every" label="Minutes between checks" type="number" value={every} onChange={setEvery} error={problem} help="From 5 to 60." />
          <Check label="Send an email as well as a message in ErpJoy" checked={email} onChange={setEmail} />
          <OwnerOnly><div>
            <button type="button" disabled={busy} onClick={() => send(watchApi.robotSetup, 'The robot has a new password, and a check is starting')}>Give the robot a new password</button>
            <span className="muted small" style={{ display: 'block', marginTop: 4 }}>Do this if signing in fails for the robot but works for you. Nobody sees the password.</span>
          </div></OwnerOnly>
        </div>
        {failed && <p className="error" role="alert">{failed}</p>}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}

function Check({ label, checked, onChange }: { label: string; checked: boolean; onChange: (on: boolean) => void }) {
  return (
    <label className="check" style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
      <input type="checkbox" checked={checked} onChange={(e) => onChange(e.target.checked)} style={{ width: 'auto' }} />
      <span>{label}</span>
    </label>
  );
}
