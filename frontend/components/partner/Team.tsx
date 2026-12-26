import { useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import type { Act } from '@/components/partner/StartChecklist';

export type TeamData = { owner: boolean; min_payout: number; staff: { id: string; email: string; joined: boolean }[] };

// Colleagues who work on the same leads and customers. Only the owner adds people, signs and says where the money goes.
export default function Team({ team, act }: { team: TeamData; act: Act }) {
  const [email, setEmail] = useState('');
  const [busy, setBusy] = useState(false);
  const add = async (e: React.FormEvent) => { e.preventDefault(); setBusy(true); if (await act('portal_team_change', { p_action: 'add', p_value: email })) setEmail(''); setBusy(false); };
  const remove = async (s: TeamData['staff'][number]) => { if (await confirmDialog(`Remove ${s.email}? They can no longer open your partner account.`, { confirmLabel: 'Remove' })) act('portal_team_change', { p_action: 'remove', p_value: s.id }); };
  const leave = async () => { if (await confirmDialog('Leave this partner account? You can no longer see its leads and customers.', { confirmLabel: 'Leave' }) && await act('portal_team_change', { p_action: 'leave', p_value: '' })) window.location.reload(); };
  return (
    <section>
      <h2>Your team</h2>
      <p className="muted">{team.owner ? 'Colleagues can work on leads and customers and see your commission. Only you can sign the agreement or change how you are paid.' : 'Only the owner of this account can add people, sign the agreement or change how you are paid.'}</p>
      {team.staff.length > 0 && <ul>{team.staff.map((s) => <li key={s.id}>{s.email} · {s.joined ? 'Joined' : 'Invited'} {team.owner && <button type="button" className="small ghost" onClick={() => remove(s)} aria-label={`Remove ${s.email}`}>Remove</button>}</li>)}</ul>}
      {!team.owner && <button type="button" onClick={leave}>Leave this partner account</button>}
      {team.owner && <form onSubmit={add} style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
        <label>Colleague’s email<input required type="email" maxLength={200} value={email} onChange={(e) => setEmail(e.target.value)} /></label><button type="submit" disabled={busy}>{busy ? 'Adding…' : 'Add'}</button></form>}
    </section>
  );
}

export type Invite = { id: string; partner: string };
// Shown to someone signed in who is not a partner yet: nobody joins without saying yes
export function Invites({ invites, onJoin, error }: { invites: Invite[]; onJoin: (id: string) => void; error: string }) {
  return (
    <section>
      <h1>You are invited</h1>
      <p>If you join, you work on that partner’s leads and customers, and the commission goes to them. If you do not know them, do nothing.</p>
      {error && <p role="alert">{error}</p>}
      <ul>{invites.map((i) => <li key={i.id}>{i.partner} <button type="button" onClick={() => onJoin(i.id)}>Join</button></li>)}</ul>
    </section>
  );
}
