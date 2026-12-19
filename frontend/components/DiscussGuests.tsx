import { useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import s from '@/styles/discuss.module.css';

// Channel admins: invite people from outside the company into this one channel, see who is in it,
// and remove them. The company's own people are added the normal way.

type Guest = { user_id: string; name: string; joined_at: string };
type Pending = { id: string; email: string; invited_at: string };
type Listing = { guests: Guest[]; pending: Pending[] };

export function GuestsDialog({ channelId, onClose }: { channelId: string; onClose: () => void }) {
  const [data, setData] = useState<Listing | null>(null);
  const [error, setError] = useState('');
  const [email, setEmail] = useState('');
  const [busy, setBusy] = useState(false);

  const load = () => rpc<Listing>('discuss', 'list_guests', { p_channel: channelId })
    .then((d) => { setData(d); setError(''); })
    .catch((e) => setError(e.message));
  useEffect(() => { load(); }, [channelId]);

  const invite = async () => {
    setBusy(true);
    try {
      await rpc('discuss', 'guest_invite', { p_channel: channelId, p_email: email.trim() });
      setEmail('');
      toast.success('Invitation sent', { detail: 'They see it after they sign in with that email, and must accept before they can read anything.' });
      await load();
    } catch (err: any) {
      toast.error('That invitation wasn’t sent', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  const remove = async (guestId: string, name: string) => {
    if (!window.confirm(`Remove ${name} from this channel? They lose access straight away.`)) return;
    setBusy(true);
    try {
      await rpc('discuss', 'guest_revoke', { p_channel: channelId, p_guest: guestId });
      await load();
    } catch (err: any) {
      toast.error('They weren’t removed', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  return (
    <Modal title="Guests in this channel" onClose={onClose}>
      {error && <p role="alert">{error}</p>}
      {!data && !error && <p className="muted" role="status">Loading…</p>}
      {data && (
        <div style={{ display: 'grid', gap: 14 }}>
          <p className="muted small">Guests are people from outside your company. They see only this channel, and only messages from the day they join.</p>
          <form style={{ display: 'flex', gap: 8 }} onSubmit={(e) => { e.preventDefault(); invite(); }}>
            <input type="email" aria-label="Guest email" placeholder="name@example.com" value={email} maxLength={254} onChange={(e) => setEmail(e.target.value)} style={{ flex: 1 }} />
            <button type="submit" className="primary" disabled={busy || !email.trim()}>Invite</button>
          </form>
          {!data.guests.length && !data.pending.length && <p className="muted">No guests yet.</p>}
          {data.guests.map((g) => (
            <div key={g.user_id} className={s.botRow}>
              <div><strong>{g.name}</strong><div className="small muted">Joined {new Date(g.joined_at).toLocaleDateString()}</div></div>
              <button type="button" className="ghost small" disabled={busy} onClick={() => remove(g.user_id, g.name)}>Remove</button>
            </div>
          ))}
          {data.pending.map((p) => (
            <div key={p.id} className={s.botRow}>
              <div><strong>{p.email}</strong><div className="small muted">Invited, waiting to accept</div></div>
            </div>
          ))}
        </div>
      )}
    </Modal>
  );
}
