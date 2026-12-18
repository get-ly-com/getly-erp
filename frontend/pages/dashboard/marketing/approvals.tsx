import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { dateTimeText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Campaign approvals (8610). When a company turns this on, email, SMS and WhatsApp campaigns need an owner or admin
// to approve them before they can go out. Changing a campaign after approval means it has to be approved again.

export default function ApprovalsPage() {
  return <AppShell><ApprovalsApp /></AppShell>;
}

type Kind = 'email' | 'sms' | 'whatsapp';
type Waiting = { id: string; kind: Kind; campaign_id: string; name: string; recipients: number | null; request_note: string | null; requested_at: string; requested_by: string | null; requested_by_name: string | null };
type DraftRow = { kind: Kind; id: string; name: string; created_at: string };
type Approved = { id: string; kind: Kind; campaign_id: string; name: string; recipients: number | null; decided_at: string; self_approved: boolean; decided_by_name: string | null };
type History = { id: number; kind: Kind; action: 'submitted' | 'approved' | 'rejected' | 'cleared' | 'withdrawn'; note: string | null; at: string; name: string | null; actor_name: string | null };
type Overview = {
  settings: { enabled: boolean; min_recipients: number | null };
  can_manage: boolean; me: string | null; managers: number;
  waiting: Waiting[]; drafts: DraftRow[]; approved: Approved[]; history: History[];
};

const KIND: Record<Kind, string> = { email: 'Email', sms: 'SMS', whatsapp: 'WhatsApp' };
const ACTION: Record<History['action'], { label: string; badge: string }> = {
  submitted: { label: 'Sent for approval', badge: 'pending' },
  approved: { label: 'Approved', badge: 'paid' },
  rejected: { label: 'Rejected', badge: 'cancelled' },
  cleared: { label: 'Approval removed', badge: 'draft' },
  withdrawn: { label: 'Taken back', badge: 'draft' }
};
const people = (n: number | null) => (n == null ? '-' : `${n.toLocaleString()} ${n === 1 ? 'person' : 'people'}`);
const campaignLink = (kind: Kind, id: string) =>
  kind === 'email' ? `/dashboard/marketing/campaign/${id}` : kind === 'sms' ? '/dashboard/marketing/sms' : '/dashboard/marketing/whatsapp';

function ApprovalsApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [deciding, setDeciding] = useState<{ row: Waiting; approve: boolean } | null>(null);
  const [asking, setAsking] = useState<DraftRow | null>(null);
  const [note, setNote] = useState('');
  const [settings, setSettings] = useState<{ enabled: boolean; min: string } | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Overview>('marketing', 'approval_overview', {});
      setData(d);
      setSettings({ enabled: d.settings.enabled, min: d.settings.min_recipients ? String(d.settings.min_recipients) : '' });
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const saveSettings = (e: FormEvent) => {
    e.preventDefault();
    if (!settings) return;
    run(async () => {
      try {
        await rpc('marketing', 'approval_settings_save', { p_data: { enabled: settings.enabled, min_recipients: settings.min } });
        toast.success(settings.enabled ? 'Approval is on' : 'Approval is off');
        await load();
      } catch (err: any) { toast.error('Couldn’t save', { detail: err.message }); }
    });
  };

  const decide = (e: FormEvent) => {
    e.preventDefault();
    if (!deciding) return;
    run(async () => {
      try {
        await rpc('marketing', 'approval_decide', { p_approval: deciding.row.id, p_approve: deciding.approve, p_note: note });
        toast.success(deciding.approve ? 'Approved. It can go out now.' : 'Rejected. They’ll see your note.');
        setDeciding(null); setNote('');
        await load();
      } catch (err: any) { toast.error('Couldn’t save your decision', { detail: err.message }); }
    });
  };

  const ask = (e: FormEvent) => {
    e.preventDefault();
    if (!asking) return;
    run(async () => {
      try {
        await rpc('marketing', 'approval_submit', { p_kind: asking.kind, p_id: asking.id, p_note: note });
        toast.success('Sent for approval');
        setAsking(null); setNote('');
        await load();
      } catch (err: any) { toast.error('Couldn’t send it for approval', { detail: err.message }); }
    });
  };

  const withdraw = async (row: Waiting) => {
    if (!(await confirmDialog(`Take back the approval request for ${row.name}?`, { confirmLabel: 'Take it back' }))) return;
    run(async () => {
      try { await rpc('marketing', 'approval_withdraw', { p_approval: row.id }); toast.success('Request taken back'); await load(); }
      catch (err: any) { toast.error('Couldn’t take it back', { detail: err.message }); }
    });
  };

  const head = <PageHead title="Campaign approvals" line="Have an owner or admin check email, SMS and WhatsApp campaigns before they go out." />;

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Approvals didn’t load" message={error} onRetry={load} /></div>;
  if (!data || !settings) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={4} columns={4} /></div>;

  const onlyOne = data.managers <= 1;

  return (
    <div className="stack">
      <MarketingNav />
      {head}

      <div className="stats">
        <Stat label="Waiting" value={String(data.waiting.length)} tone={data.waiting.length ? 'warn' : undefined} note="Need a decision" />
        <Stat label="Approved" value={String(data.approved.length)} note="Ready to go out" />
        <Stat label="Approval" value={data.settings.enabled ? 'On' : 'Off'}
          note={data.settings.enabled ? (data.settings.min_recipients ? `For ${people(data.settings.min_recipients)} or more` : 'For every campaign') : 'Anyone can send'} />
      </div>

      <section className="card">
        <h3 className={m.title}>Settings</h3>
        <form className="stack" onSubmit={saveSettings}>
          <label className={`check ${m.check}`}>
            <input type="checkbox" checked={settings.enabled} disabled={!data.can_manage} onChange={(e) => setSettings({ ...settings, enabled: e.target.checked })} />
            Campaigns need approval before they go out
          </label>
          <label>Only when it goes to this many people or more (leave empty for every campaign)
            <input type="number" min={1} inputMode="numeric" value={settings.min} disabled={!data.can_manage || !settings.enabled}
              onChange={(e) => setSettings({ ...settings, min: e.target.value })} placeholder="Every campaign" />
          </label>
          {onlyOne && <p className="muted small">Your company has one owner or admin, so they can approve their own campaigns. Each one is noted in the history.</p>}
          {data.can_manage ? <div><button className="primary" disabled={busy}>Save</button></div>
            : <p className="muted small">Only owners and admins can change this.</p>}
        </form>
      </section>

      <section className="card">
        <h3 className={m.title}>Waiting for a decision</h3>
        {data.waiting.length === 0 ? (
          <EmptyState compact icon="check" title="Nothing waiting" line="Campaigns sent for approval show up here." />
        ) : (
          <div className="table-wrap"><table>
            <caption className="sr-only">Campaigns waiting for approval</caption>
            <thead><tr><th scope="col">Campaign</th><th scope="col">Type</th><th scope="col" className="num">Goes to</th><th scope="col">Asked by</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{data.waiting.map((w) => {
              const mine = w.requested_by === data.me;
              const canDecide = data.can_manage && (!mine || onlyOne);
              return (
                <tr key={w.id}>
                  <td className="wrap"><Link href={campaignLink(w.kind, w.campaign_id)}><strong>{w.name}</strong></Link>{w.request_note && <div className="muted small">{w.request_note}</div>}</td>
                  <td>{KIND[w.kind]}</td>
                  <td className="num">{people(w.recipients)}</td>
                  <td className="wrap">{w.requested_by_name || 'Someone'}<div className="muted small">{dateTimeText(w.requested_at)}</div></td>
                  <td className={m.row}>
                    {canDecide && <button className="primary" disabled={busy} onClick={() => { setNote(''); setDeciding({ row: w, approve: true }); }}>Approve</button>}
                    {canDecide && <button disabled={busy} onClick={() => { setNote(''); setDeciding({ row: w, approve: false }); }}>Reject</button>}
                    {data.can_manage && mine && !onlyOne && <span className="muted small">Another owner or admin decides</span>}
                    {(mine || data.can_manage) && <button className="ghost" disabled={busy} onClick={() => withdraw(w)}>Take back</button>}
                  </td>
                </tr>
              );
            })}</tbody>
          </table></div>
        )}
      </section>

      {data.drafts.length > 0 && (
        <section className="card">
          <h3 className={m.title}>Drafts not yet sent for approval</h3>
          <div className="table-wrap"><table>
            <caption className="sr-only">Draft campaigns</caption>
            <thead><tr><th scope="col">Campaign</th><th scope="col">Type</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{data.drafts.map((d) => (
              <tr key={`${d.kind}-${d.id}`}>
                <td className="wrap"><Link href={campaignLink(d.kind, d.id)}>{d.name}</Link></td>
                <td>{KIND[d.kind]}</td>
                <td><button disabled={busy} onClick={() => { setNote(''); setAsking(d); }}>Send for approval</button></td>
              </tr>
            ))}</tbody>
          </table></div>
        </section>
      )}

      <section className="card">
        <h3 className={m.title}>Approved and ready</h3>
        {data.approved.length === 0 ? <p className="muted small">None right now. If someone changes an approved campaign, it needs approval again.</p> : (
          <ul className="stack">{data.approved.map((a) => (
            <li key={a.id}><Link href={campaignLink(a.kind, a.campaign_id)}>{a.name}</Link> <span className="muted small">
              {KIND[a.kind]} · {people(a.recipients)} · approved by {a.decided_by_name || 'someone'} {dateTimeText(a.decided_at)}{a.self_approved ? ' (own request)' : ''}</span></li>
          ))}</ul>
        )}
      </section>

      <section className="card">
        <h3 className={m.title}>History</h3>
        {data.history.length === 0 ? <p className="muted small">Nothing yet.</p> : (
          <div className="table-wrap"><table>
            <caption className="sr-only">Approval history</caption>
            <thead><tr><th scope="col">When</th><th scope="col">Campaign</th><th scope="col">What happened</th><th scope="col">Who</th></tr></thead>
            <tbody>{data.history.map((h) => (
              <tr key={h.id}>
                <td>{dateTimeText(h.at)}</td>
                <td className="wrap">{h.name || '-'} <span className="muted small">{KIND[h.kind]}</span></td>
                <td className="wrap"><span className={`badge ${ACTION[h.action].badge}`}>{ACTION[h.action].label}</span>{h.note && <div className="muted small">{h.note}</div>}</td>
                <td>{h.actor_name || 'System'}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      {deciding && (
        <Modal title={deciding.approve ? `Approve ${deciding.row.name}?` : `Reject ${deciding.row.name}?`} onClose={() => setDeciding(null)}>
          <form className="stack" onSubmit={decide}>
            <p className="small">{deciding.approve ? 'Once approved, it can be scheduled or sent. If anyone changes it, it needs approval again.' : 'Say what to fix. They’ll see your note.'}</p>
            <label>{deciding.approve ? 'Note (optional)' : 'Why it was rejected'}
              <textarea value={note} maxLength={500} required={!deciding.approve} onChange={(e) => setNote(e.target.value)} />
            </label>
            <div className={m.row}>
              <button type="button" className="ghost" onClick={() => setDeciding(null)}>Cancel</button>
              <button className="primary" disabled={busy}>{deciding.approve ? 'Approve' : 'Reject'}</button>
            </div>
          </form>
        </Modal>
      )}

      {asking && (
        <Modal title={`Send ${asking.name} for approval?`} onClose={() => setAsking(null)}>
          <form className="stack" onSubmit={ask}>
            <label>Note for the approver (optional)
              <textarea value={note} maxLength={500} onChange={(e) => setNote(e.target.value)} />
            </label>
            <div className={m.row}>
              <button type="button" className="ghost" onClick={() => setAsking(null)}>Cancel</button>
              <button className="primary" disabled={busy}>Send for approval</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}
