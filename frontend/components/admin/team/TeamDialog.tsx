import { FormEvent, useState } from 'react';
import Modal from '@/components/Modal';
import { SelectField, TextField, focusFirst } from '@/components/admin/FormFields';
import { errorText } from '@/components/admin/AdminKit';
import { type AdminRole, INVITE_ROLES, ROLES, type TeamPerson, codeProblem, emailProblem, teamApi } from '@/lib/adminTeam';
import { confirmCode } from '@/lib/newCode';
import useSubmit from '@/lib/useSubmit';

export type TeamAsk = { kind: 'invite' } | { kind: 'role' | 'reset' | 'remove'; person: TeamPerson };

const options = (roles: AdminRole[]) => roles.map((value) => ({ value, label: ROLES[value].name }));

const wording = (ask: TeamAsk) => {
  if (ask.kind === 'invite') return { title: 'Invite someone', confirm: 'Send invitation', line: 'They get an email with a link. They must sign in as this person, with two steps, and accept within 3 days.' };
  const { email } = ask.person;
  if (ask.kind === 'role') return { title: `Change role of ${email}`, confirm: 'Change role', line: 'It takes effect at once.' };
  if (ask.kind === 'reset') return { title: `Reset two-step sign-in of ${email}`, confirm: 'Reset', line: 'For someone who lost their phone. Call them first to be sure it is them. They are signed out, and set up a new code at the next sign-in.' };
  return { title: `Remove ${email}`, confirm: 'Remove', line: 'They can’t open the admin panel any more, from now on. Their own ErpJoy account stays.' };
};

async function send(ask: TeamAsk, email: string, role: AdminRole): Promise<string> {
  if (ask.kind === 'invite') {
    const { emailed } = await teamApi.invite(email, role);
    return emailed ? `Invitation sent to ${email.trim()}` : `Invited, but the email didn’t go. Ask them to open ${window.location.origin}/admin-invite`;
  }
  const { user_id: id, email: who } = ask.person;
  if (ask.kind === 'role') { await teamApi.setRole(id, role); return `${who} is now: ${ROLES[role].name}`; }
  if (ask.kind === 'reset') { await teamApi.resetTwoStep(id); return `Two-step sign-in of ${who} was reset`; }
  await teamApi.remove(id);
  return `${who} was removed`;
}

// Every change to the team asks for a new code, so an open screen or a stolen sign-in is not enough
export default function TeamDialog({ ask, onDone, onClose }: { ask: TeamAsk; onDone: (text: string) => void; onClose: () => void }) {
  const [email, setEmail] = useState('');
  const [role, setRole] = useState<AdminRole>(ask.kind === 'invite' ? 'support' : ask.person.role);
  const [code, setCode] = useState('');
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [failed, setFailed] = useState('');
  const { busy, run } = useSubmit();
  const text = wording(ask);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const badEmail = ask.kind === 'invite' ? emailProblem(email) : null;
    const sameRole = ask.kind === 'role' && role === ask.person.role ? 'They already have this role.' : null;
    const badCode = codeProblem(code);
    const found = { ...(badEmail && { email: badEmail }), ...(sameRole && { role: sameRole }), ...(badCode && { code: badCode }) };
    setErrors(found);
    if (Object.keys(found).length) return focusFirst('team', found);
    run(async () => {
      setFailed('');
      try {
        await confirmCode(code);
        onDone(await send(ask, email, role));
      } catch (err) {
        setCode('');   // a code works once
        setFailed(errorText(err));
      }
    });
  };

  return (
    <Modal title={text.title} onClose={onClose}>
      <form onSubmit={submit} noValidate>
        <p className="muted">{text.line}</p>
        <div className="stack">
          {ask.kind === 'invite' && <TextField id="team-email" label="Email" type="email" value={email} onChange={setEmail} error={errors.email} autoFocus />}
          {(ask.kind === 'invite' || ask.kind === 'role') && (
            <SelectField id="team-role" label="Role" value={role} onChange={(v) => setRole(v as AdminRole)} error={errors.role} help={ROLES[role].line}
              options={options(ask.kind === 'invite' ? INVITE_ROLES : ['owner', ...INVITE_ROLES])} />
          )}
          <label htmlFor="team-code">Your two-step code
            <input id="team-code" inputMode="numeric" autoComplete="one-time-code" maxLength={7} value={code} onChange={(e) => setCode(e.target.value)}
              aria-invalid={errors.code ? true : undefined} aria-describedby="team-code-note" />
            <span id="team-code-note" className={errors.code ? 'small' : 'muted small'} style={errors.code ? { color: 'var(--danger)' } : undefined}>{errors.code || 'The 6 digits in your authenticator app now.'}</span>
          </label>
        </div>
        {failed && <p className="error" role="alert">{failed}</p>}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className={ask.kind === 'remove' ? 'danger' : 'primary'} disabled={busy}>{busy ? 'Saving' : text.confirm}</button>
        </div>
      </form>
    </Modal>
  );
}
