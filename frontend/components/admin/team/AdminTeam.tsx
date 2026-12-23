import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { Banner, Section, errorText } from '@/components/admin/AdminKit';
import TeamDialog, { type TeamAsk } from '@/components/admin/team/TeamDialog';
import { ROLES, type Team, type TeamInvite, type TeamPerson, teamApi } from '@/lib/adminTeam';
import { formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// Who can open the admin panel, and what each of them can do
export default function AdminTeam() {
  const [team, setTeam] = useState<Team | null>(null);
  const [error, setError] = useState('');
  const [ask, setAsk] = useState<TeamAsk | null>(null);
  const load = useCallback(() => teamApi.team().then((t) => { setTeam(t); setError(''); }).catch((err) => setError(errorText(err))), []);
  useEffect(() => { load(); }, [load]);
  const done = (text: string) => { setAsk(null); toast.success(text); load(); };

  if (error) return <ErrorNotice title="We couldn’t load the team" message={error} onRetry={load} />;
  if (!team) return <Skeleton width="100%" height={160} />;
  const owners = team.people.filter((p) => p.role === 'owner').length;
  return (
    <div className="card">
      <Section title="Admin team" line="Each person sees and changes only what their role covers. Every owner gets an email when this team changes.">
        {owners === 1 && <Banner>You are the only owner. If you lose your phone, nobody else here can reset your two-step sign-in.</Banner>}
        <div className="table-wrap"><table className="table">
          <thead><tr><th>Email</th><th>Role</th><th>Two-step sign-in</th><th>Last sign-in</th><th><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>{team.people.map((p) => <PersonRow key={p.user_id} person={p} onAsk={setAsk} />)}</tbody>
        </table></div>
        <div><button type="button" className="primary" onClick={() => setAsk({ kind: 'invite' })}>Invite someone</button></div>
      </Section>
      {team.invites.length > 0 && <Invites rows={team.invites} onChanged={load} />}
      <Section title="What each role can do">
        <dl style={{ display: 'grid', gap: 10, margin: 0 }}>
          {Object.entries(ROLES).map(([key, r]) => <div key={key}><dt><strong>{r.name}</strong></dt><dd className="muted" style={{ margin: 0 }}>{r.line}</dd></div>)}
        </dl>
      </Section>
      {ask && <TeamDialog ask={ask} onDone={done} onClose={() => setAsk(null)} />}
    </div>
  );
}

function PersonRow({ person: p, onAsk }: { person: TeamPerson; onAsk: (ask: TeamAsk) => void }) {
  return (
    <tr>
      <td>{p.email}{p.me && <span className="muted"> (you)</span>}</td>
      <td>{ROLES[p.role].name}</td>
      <td>{p.two_step ? 'On' : <span className="badge pending">Not set up</span>}</td>
      <td>{p.last_sign_in_at ? formatDate(p.last_sign_in_at) : 'Never'}</td>
      <td>
        {!p.me && (
          <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6, justifyContent: 'flex-end' }}>
            <button type="button" className="small" aria-label={`Change role of ${p.email}`} onClick={() => onAsk({ kind: 'role', person: p })}>Change role</button>
            {p.two_step && <button type="button" className="small" aria-label={`Reset two-step sign-in of ${p.email}`} onClick={() => onAsk({ kind: 'reset', person: p })}>Reset two-step</button>}
            <button type="button" className="small ghost danger" aria-label={`Remove ${p.email}`} onClick={() => onAsk({ kind: 'remove', person: p })}>Remove</button>
          </div>
        )}
      </td>
    </tr>
  );
}

function Invites({ rows, onChanged }: { rows: TeamInvite[]; onChanged: () => void }) {
  const { busy, run } = useSubmit();
  const cancel = (i: TeamInvite) => run(async () => {
    try { await teamApi.cancelInvite(i.id); toast.success('Invitation cancelled'); onChanged(); } catch (err) { toast.error(errorText(err)); }
  });
  return (
    <Section title="Waiting to accept">
      <ul style={{ display: 'grid', gap: 8, margin: 0, padding: 0, listStyle: 'none' }}>
        {rows.map((i) => (
          <li key={i.id} style={{ display: 'flex', flexWrap: 'wrap', gap: 10, alignItems: 'baseline' }}>
            <strong>{i.email}</strong><span>{ROLES[i.role].name}</span>
            <span className="muted">{i.ended ? 'Ran out. Invite them again.' : `Open until ${formatDate(i.expires_at)}`}</span>
            <button type="button" className="small" disabled={busy} aria-label={`Cancel the invitation for ${i.email}`} onClick={() => cancel(i)}>Cancel</button>
          </li>
        ))}
      </ul>
    </Section>
  );
}
