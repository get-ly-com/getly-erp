import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SecurityNav from '@/components/SecurityNav';
import Skeleton from '@/components/Skeleton';
import TempAccessLinks from '@/components/TempAccessLinks';
import { PageHead } from '@/components/AccountingKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Two kinds of temporary access. Links for guests (migration 8810): someone without an account, made by an owner or admin.
// Higher rights for members (core.elevations): a viewer or accountant asks for accountant or admin rights for a set time,
// an owner or admin approves, the person switches it on, and it ends by itself (timer every 5 minutes, 8763).
export default function TemporaryAccess() {
  return <AppShell><TemporaryAccessPage /></AppShell>;
}

function TemporaryAccessPage() {
  const manager = useAccount()?.isManager;
  const [tab, setTab] = useState<'links' | 'members'>('links');
  const shown = manager ? tab : 'members';
  return (
    <div className="stack">
      <PageHead title="Temporary access" line={shown === 'links'
        ? 'Let someone in for a set time without giving them an account or a password. It ends by itself.'
        : 'Ask for accountant or admin rights for a set time. An owner or admin approves, and the rights end by themselves.'} />
      <SecurityNav />
      {manager && (
        <div className="tabs" role="tablist" aria-label="Kind of temporary access">
          <button role="tab" aria-selected={tab === 'links'} className={tab === 'links' ? 'active' : ''} onClick={() => setTab('links')}>Links for guests</button>
          <button role="tab" aria-selected={tab === 'members'} className={tab === 'members' ? 'active' : ''} onClick={() => setTab('members')}>Higher rights for members</button>
        </div>
      )}
      {shown === 'links' ? <TempAccessLinks /> : <TemporaryAccessApp />}
    </div>
  );
}

type Elevation = {
  id: string; who: string | null; from_role: string; to_role: string; reason: string; minutes: number;
  status: 'pending' | 'approved' | 'active' | 'ended' | 'rejected' | 'cancelled' | 'lapsed';
  requested_at: string; decided_at: string | null; decision_note: string | null; decided_by: string | null;
  activated_at: string | null; ends_at: string | null; ended_at: string | null; end_reason: string | null; ended_by: string | null; mine: boolean;
};
type Overview = {
  role: string; can_approve: boolean; can_manage: boolean; enabled: boolean; needs_step_up: boolean; has_step_up: boolean;
  mine: Elevation[]; pending: Elevation[]; active: Elevation[]; history: Elevation[];
};

const ROLE: Record<string, string> = { owner: 'Owner', admin: 'Admin', accountant: 'Accountant', viewer: 'Viewer' };
const STATUS: Record<Elevation['status'], string> = {
  pending: 'Waiting for approval', approved: 'Approved, not switched on', active: 'On now', ended: 'Ended',
  rejected: 'Turned down', cancelled: 'Cancelled', lapsed: 'Lapsed'
};
const END_REASON: Record<string, string> = {
  expired: 'time ran out', ended_by_user: 'ended early', revoked: 'ended by an owner or admin', role_changed: 'role changed', left_company: 'left the company'
};
const DURATIONS = [15, 30, 60, 120, 240, 480];
const duration = (m: number) => (m < 60 ? `${m} minutes` : m === 60 ? '1 hour' : `${m / 60} hours`);

function minutesLeft(endsAt: string | null, now: number) {
  if (!endsAt) return '';
  const left = Math.max(0, Math.round((new Date(endsAt).getTime() - now) / 60000));
  return left >= 60 ? `${Math.floor(left / 60)} h ${left % 60} min left` : `${left} min left`;
}

function TemporaryAccessApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [now, setNow] = useState(() => Date.now());
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    setError('');
    return rpc<Overview>('core', 'elevation_list').then(setData).catch((e) => setError(e.message || 'Temporary access did not load.'));
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => { const t = setInterval(() => setNow(Date.now()), 30000); return () => clearInterval(t); }, []);

  // Switching on or ending changes the person's role, so reload the whole app to pick up the new menus and rights.
  const act = (label: string, call: () => Promise<unknown>, reloadApp = false) => run(async () => {
    try {
      await call();
      toast.success(label);
      if (reloadApp) window.location.reload(); else load();
    } catch (err: any) { toast.error('That did not work', { detail: err.message }); }
  });

  if (error && !data) return <ErrorNotice title="Temporary access didn't load" message={error} onRetry={load} />;
  if (!data) return <Skeleton height={220} />;

  return (
    <div className="stack">
      {!data.enabled && <p className="card muted">Your company has switched off temporary access requests.</p>}
      {data.enabled && <AskForm data={data} busy={busy} onAsk={(role, minutes, reason) =>
        act('Request sent', () => rpc('core', 'elevation_request', { p_to_role: role, p_minutes: minutes, p_reason: reason }))} />}
      <MyRequests list={data.mine} now={now} busy={busy}
        onSwitchOn={(id) => act('Temporary access is on', () => rpc('core', 'elevation_activate', { p_id: id }), true)}
        onEnd={(id) => act('Temporary access ended', () => rpc('core', 'elevation_end', { p_id: id }), true)} />
      {data.can_manage && <ManagerLists data={data} now={now} busy={busy}
        onDecide={(id, approve, note) => act(approve ? 'Approved' : 'Turned down',
          () => rpc('core', 'elevation_decide', { p_id: id, p_approve: approve, p_note: note }))}
        onEnd={(id) => act('Temporary access ended', () => rpc('core', 'elevation_end', { p_id: id }))} />}
    </div>
  );
}

function AskForm({ data, busy, onAsk }: { data: Overview; busy: boolean; onAsk: (role: string, minutes: number, reason: string) => void }) {
  const choices = data.role === 'viewer' ? ['accountant', 'admin'] : data.role === 'accountant' ? ['admin'] : [];
  const [role, setRole] = useState(choices[0] || 'admin');
  const [minutes, setMinutes] = useState(60);
  const [reason, setReason] = useState('');
  if (choices.length === 0) {
    return <p className="card muted">You are {ROLE[data.role]?.toLowerCase() || data.role}, so you already have this access or more.</p>;
  }
  return (
    <section className="card stack" aria-labelledby="ta-ask">
      <h2 id="ta-ask">Ask for temporary access</h2>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); onAsk(role, minutes, reason.trim()); setReason(''); }}>
        <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
          <label className="stack" style={{ gap: 4 }}>
            <span>Access</span>
            <select value={role} onChange={(e) => setRole(e.target.value)}>{choices.map((c) => <option key={c} value={c}>{ROLE[c]}</option>)}</select>
          </label>
          <label className="stack" style={{ gap: 4 }}>
            <span>For how long</span>
            <select value={minutes} onChange={(e) => setMinutes(Number(e.target.value))}>{DURATIONS.map((m) => <option key={m} value={m}>{duration(m)}</option>)}</select>
          </label>
        </div>
        <label className="stack" style={{ gap: 4 }}>
          <span>Why you need it</span>
          <textarea required minLength={10} maxLength={500} rows={2} value={reason} onChange={(e) => setReason(e.target.value)}
            placeholder="For example: post the month-end journals while the accountant is away" />
        </label>
        <p className="muted" style={{ margin: 0 }}>The time starts when you switch it on after approval, not when you ask.</p>
        <div><button type="submit" className="btn primary" disabled={busy || reason.trim().length < 10}>Send request</button></div>
      </form>
    </section>
  );
}

function MyRequests({ list, now, busy, onSwitchOn, onEnd }: {
  list: Elevation[]; now: number; busy: boolean; onSwitchOn: (id: string) => void; onEnd: (id: string) => void;
}) {
  return (
    <section className="card stack" aria-labelledby="ta-mine">
      <h2 id="ta-mine">Your requests</h2>
      {list.length === 0 ? <EmptyState icon="inbox" title="No requests yet" line="Requests you send show up here, with their answer." compact /> : (
        <div className="table-wrap"><table>
          <thead><tr><th>Asked</th><th>Access</th><th>Time</th><th>Status</th><th></th></tr></thead>
          <tbody>{list.map((e) => (
            <tr key={e.id}>
              <td>{formatDate(e.requested_at)}</td>
              <td>{ROLE[e.from_role]} to {ROLE[e.to_role]}</td>
              <td>{duration(e.minutes)}</td>
              <td>
                {STATUS[e.status]}{e.status === 'active' ? `, ${minutesLeft(e.ends_at, now)}` : ''}
                {e.status === 'ended' && e.end_reason ? <div className="muted">{END_REASON[e.end_reason] || e.end_reason}</div> : null}
                {e.decision_note ? <div className="muted">Note: {e.decision_note}</div> : null}
              </td>
              <td style={{ whiteSpace: 'nowrap' }}>
                {e.status === 'approved' && <button type="button" className="btn small primary" disabled={busy} onClick={() => onSwitchOn(e.id)}>Switch on</button>}
                {e.status === 'active' && <button type="button" className="btn small ghost" disabled={busy} onClick={() => onEnd(e.id)}>End now</button>}
                {(e.status === 'pending' || e.status === 'approved') && <>{' '}<button type="button" className="btn small ghost" disabled={busy} onClick={() => onEnd(e.id)}>Cancel</button></>}
              </td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
    </section>
  );
}

function ManagerLists({ data, now, busy, onDecide, onEnd }: {
  data: Overview; now: number; busy: boolean; onDecide: (id: string, approve: boolean, note: string | null) => void; onEnd: (id: string) => void;
}) {
  const turnDown = (id: string) => {
    const note = window.prompt('Why are you turning this down? They will see your note.');
    if (note && note.trim()) onDecide(id, false, note.trim());
  };
  return (
    <>
      <section className="card stack" aria-labelledby="ta-pending">
        <h2 id="ta-pending">Waiting for your answer</h2>
        {!data.can_approve && data.pending.length > 0 && <p className="muted">You are on temporary access yourself, so another owner or admin has to answer.</p>}
        {data.pending.length === 0 ? <EmptyState icon="inbox" title="Nothing waiting" line="When someone asks for temporary access, the request shows up here." compact /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Asked</th><th>Who</th><th>Access</th><th>Time</th><th>Why</th><th></th></tr></thead>
            <tbody>{data.pending.map((e) => (
              <tr key={e.id}>
                <td>{formatDate(e.requested_at)}</td><td>{e.who || '-'}</td><td>{ROLE[e.from_role]} to {ROLE[e.to_role]}</td>
                <td>{duration(e.minutes)}</td><td className="muted">{e.reason}</td>
                <td style={{ whiteSpace: 'nowrap' }}>
                  {data.can_approve && !e.mine ? (
                    <>
                      <button type="button" className="btn small primary" disabled={busy} onClick={() => onDecide(e.id, true, null)}>Approve</button>{' '}
                      <button type="button" className="btn small ghost" disabled={busy} onClick={() => turnDown(e.id)}>Turn down</button>
                    </>
                  ) : <span className="muted">{e.mine ? 'Your own request' : ''}</span>}
                </td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      <section className="card stack" aria-labelledby="ta-active">
        <h2 id="ta-active">On now or approved</h2>
        {data.active.length === 0 ? <EmptyState icon="lock" title="Nobody has temporary access" line="People on temporary access show up here with the time they have left." compact /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Who</th><th>Access</th><th>Status</th><th>Approved by</th><th></th></tr></thead>
            <tbody>{data.active.map((e) => (
              <tr key={e.id}>
                <td>{e.who || '-'}</td><td>{ROLE[e.from_role]} to {ROLE[e.to_role]}</td>
                <td>{STATUS[e.status]}{e.status === 'active' ? `, ${minutesLeft(e.ends_at, now)}` : ''}</td>
                <td>{e.decided_by || '-'}</td>
                <td>{e.status === 'active' && <button type="button" className="btn small ghost" disabled={busy} onClick={() => onEnd(e.id)}>End now</button>}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      <section className="card stack" aria-labelledby="ta-history">
        <h2 id="ta-history">Past requests</h2>
        {data.history.length === 0 ? <p className="muted">None yet.</p> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Asked</th><th>Who</th><th>Access</th><th>Outcome</th><th>Answered by</th></tr></thead>
            <tbody>{data.history.map((e) => (
              <tr key={e.id}>
                <td>{formatDate(e.requested_at)}</td><td>{e.who || '-'}</td><td>{ROLE[e.from_role]} to {ROLE[e.to_role]}, {duration(e.minutes)}</td>
                <td>{STATUS[e.status]}{e.end_reason ? `, ${END_REASON[e.end_reason] || e.end_reason}` : ''}</td>
                <td>{e.decided_by || '-'}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>
    </>
  );
}
