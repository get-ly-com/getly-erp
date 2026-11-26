import { FormEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { ChangeDiff, ChangeHistory, NoRecord, PersonalForm, PersonalView } from '@/components/HrPersonal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// My details: your own personal details and emergency contacts, private to you and HR. You ask for a change; HR approves
// it. HR also sees the queue of requests from everyone here. Server side: hr.personal_* in migration 882.
export default function MyDetails() {
  return <AppShell><MyDetailsApp /></AppShell>;
}

type Tab = 'mine' | 'queue' | 'recent';

function MyDetailsApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab | null>(null);
  const [editing, setEditing] = useState(false);
  const [deciding, setDeciding] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const result = await rpc('hr', 'personal_overview', {});
      setData(result);
      setTab((t) => t || (result.is_hr && result.queue?.length ? 'queue' : 'mine'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const act = (work: () => Promise<any>, done: string) => run(async () => {
    try {
      await work();
      toast.success(done);
      await load();
      return true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      return false;
    }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>My details</h1>
        <p className="muted">Your personal details and emergency contacts. Only you and HR can see them.</p>
      </div>
      {data?.record && (
        <div className="row-actions">
          <button className="primary always" onClick={() => setEditing(true)}>{data.record.pending ? 'Change my request' : 'Ask for a change'}</button>
        </div>
      )}
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="Your details didn’t load" message={error} onRetry={() => load()} /> : <SkeletonTable rows={6} columns={2} />}</div>;

  const record = data.record;
  const queue: any[] = data.queue || [];
  const tabs: [Tab, string][] = [
    ['mine', 'My details'],
    ...(data.is_hr ? [['queue', `Change requests${queue.length ? ` (${queue.length})` : ''}`] as [Tab, string], ['recent', 'Recent decisions'] as [Tab, string]] : []),
  ];

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      {tabs.length > 1 && (
        <div className="tabs" role="tablist">
          {tabs.map(([key, label]) => (
            <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
          ))}
        </div>
      )}

      {tab === 'mine' && (!record ? <NoRecord /> : (
        <>
          {record.pending && (
            <div className="card">
              <div className="row-actions" style={{ justifyContent: 'space-between', flexWrap: 'wrap', marginBottom: 8 }}>
                <h2 style={{ margin: 0 }}>Waiting for HR</h2>
                <button className="small ghost" disabled={busy} onClick={async () => {
                  if ((await confirmDialog('Withdraw this change request?'))) act(() => rpc('hr', 'personal_withdraw', { p_change: record.pending.id }), 'Request withdrawn');
                }}>Withdraw</button>
              </div>
              <p className="muted small" style={{ marginTop: 0 }}>Sent {formatDate(record.pending.requested_at)}. Your details below change once HR approves.</p>
              <ChangeDiff change={record.pending} />
            </div>
          )}
          <PersonalView record={record} />
          <div className="card">
            <h2>History</h2>
            <div style={{ marginTop: 12 }}><ChangeHistory rows={(record.history || []).filter((c: any) => c.status !== 'pending')} /></div>
          </div>
          <p className="muted small">Bank details for your pay are kept by payroll. Ask HR if they need to change.</p>
        </>
      ))}

      {tab === 'queue' && data.is_hr && (
        queue.length === 0
          ? <div className="card"><EmptyState tone="done" icon="inbox" title="No change requests" line="When someone asks to change their personal details, it shows here for you to approve." /></div>
          : (
            <div className="stack">
              {queue.map((c) => (
                <div key={c.id} className="card">
                  <div className="row-actions" style={{ justifyContent: 'space-between', flexWrap: 'wrap', marginBottom: 8 }}>
                    <div>
                      <Link href={`/dashboard/hr/employee/${c.employee_id}`}><b>{c.employee}</b></Link>
                      <div className="muted small">{c.job_title ? `${c.job_title}, ` : ''}asked {formatDate(c.requested_at)}</div>
                    </div>
                    <div className="row-actions">
                      <button className="small" disabled={busy} onClick={() => setDeciding(c)}>Decline</button>
                      <button className="small primary" disabled={busy} onClick={() => act(() => rpc('hr', 'personal_decide', { p_change: c.id, p_approve: true, p_note: null }), `${c.employee}’s details updated`)}>Approve</button>
                    </div>
                  </div>
                  <ChangeDiff change={c} />
                  {c.note && <p className="small" style={{ margin: '8px 0 0' }}>“{c.note}”</p>}
                </div>
              ))}
            </div>
          )
      )}

      {tab === 'recent' && data.is_hr && (
        (data.recent || []).length === 0
          ? <div className="card"><EmptyState compact icon="inbox" title="Nothing decided yet" /></div>
          : <ChangeHistory rows={data.recent} showPerson />
      )}

      {editing && record && <PersonalForm record={record} mode="request" busy={busy} onClose={() => setEditing(false)}
        onSave={async (form) => {
          const ok = await act(() => rpc('hr', 'personal_request', { p_data: form }), 'Sent to HR. You will see the change once it is approved');
          if (ok) setEditing(false);
        }} />}

      {deciding && <DeclineDrawer change={deciding} busy={busy} onClose={() => setDeciding(null)}
        onDecline={async (note) => {
          const ok = await act(() => rpc('hr', 'personal_decide', { p_change: deciding.id, p_approve: false, p_note: note }), 'Request declined');
          if (ok) setDeciding(null);
        }} />}
    </div>
  );
}

function DeclineDrawer({ change, busy, onClose, onDecline }: { change: any; busy: boolean; onClose: () => void; onDecline: (note: string) => void }) {
  const [note, setNote] = useState('');
  const submit = (event: FormEvent) => { event.preventDefault(); onDecline(note); };
  return (
    <Drawer open title="Decline change request" subtitle={change.employee} onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Back</button>
        <button className="danger" form="decline-form" disabled={busy}>Decline</button>
      </>}>
      <form id="decline-form" className="form-grid" onSubmit={submit}>
        <div style={{ gridColumn: '1 / -1' }}><ChangeDiff change={change} /></div>
        <label style={{ gridColumn: '1 / -1' }}>Reason
          <textarea required rows={3} maxLength={1000} value={note} placeholder="Please send a copy of the new passport first" onChange={(e) => setNote(e.target.value)} />
          <span className="muted small">They see this reason</span>
        </label>
      </form>
    </Drawer>
  );
}
