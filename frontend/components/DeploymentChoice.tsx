// Where the company runs (migration 3050). SaaS is the only self-serve option and is what every company runs on
// today. Dedicated cloud, private cloud, on-premises and hybrid are requests the Get-ly team reviews and sets up
// by hand; nothing is provisioned automatically. Hides itself when the feature is not switched on yet.
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

type Mode = 'saas' | 'dedicated_cloud' | 'private_cloud' | 'on_prem' | 'hybrid';
type Request = {
  id: string; mode: Exclude<Mode, 'saas'>; status: 'requested' | 'in_review' | 'planned' | 'live' | 'declined' | 'withdrawn';
  details: Record<string, string>; note: string | null; team_note: string | null; requested_at: string; requested_by: string;
  build: { status: string; last_seen: string } | null;
};

const MODES: { key: Mode; title: string; line: string }[] = [
  { key: 'saas', title: 'Get-ly SaaS', line: 'Hosted and updated by Get-ly. Ready now, nothing to set up.' },
  { key: 'dedicated_cloud', title: 'Dedicated cloud', line: 'Your own database and servers, run by Get-ly, not shared with other companies.' },
  { key: 'private_cloud', title: 'Private cloud', line: 'Runs in your own cloud account (for example AWS, Azure or Google Cloud).' },
  { key: 'on_prem', title: 'On your own servers', line: 'An encrypted build installed in your building, with licence check-ins.' },
  { key: 'hybrid', title: 'Hybrid', line: 'Some parts on your servers, the rest on Get-ly SaaS.' }
];
const TITLE = Object.fromEntries(MODES.map((m) => [m.key, m.title])) as Record<Mode, string>;
const STATUS: Record<Request['status'], { label: string; cls: string }> = {
  requested: { label: 'Sent to the Get-ly team', cls: 'pending' }, in_review: { label: 'Being reviewed', cls: 'in_progress' },
  planned: { label: 'Planned', cls: 'scheduled' }, live: { label: 'Live', cls: 'active' },
  declined: { label: 'Not possible', cls: 'failed' }, withdrawn: { label: 'Withdrawn', cls: 'cancelled' }
};
const FIELDS: { key: string; label: string; hint: string }[] = [
  { key: 'region', label: 'Country or region for the data', hint: 'e.g. UAE' },
  { key: 'users', label: 'About how many people will use it', hint: 'e.g. 25' },
  { key: 'cloud_provider', label: 'Cloud provider (if any)', hint: 'e.g. Azure' },
  { key: 'data_residency', label: 'Rules the data must follow', hint: 'e.g. must stay in the country' },
  { key: 'timeline', label: 'When you need it', hint: 'e.g. by March' }
];

export default function DeploymentChoice() {
  const [data, setData] = useState<{ current: Mode; requests: Request[] } | null>(null);
  const [hidden, setHidden] = useState(false);
  const [pick, setPick] = useState<Mode | null>(null);
  const [details, setDetails] = useState<Record<string, string>>({});
  const [note, setNote] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc('accounting', 'deployment_get')); } catch { setHidden(true); }
  }, []);
  useEffect(() => { load(); }, [load]);
  if (hidden || !data) return null;

  const open = data.requests.find((r) => ['requested', 'in_review', 'planned'].includes(r.status));

  const send = (e: FormEvent) => {
    e.preventDefault();
    if (!pick || pick === 'saas') return;
    run(async () => {
      try {
        await rpc('accounting', 'deployment_request', { p_mode: pick, p_details: details, p_note: note || null });
        toast.success('Request sent', { detail: 'The Get-ly team will contact you. Nothing changes until then.' });
        setPick(null); setDetails({}); setNote('');
        load();
      } catch (err: any) { toast.error('Couldn’t send it', { detail: err.message }); }
    });
  };
  const withdraw = async (r: Request) => {
    if (!(await confirmDialog(`Withdraw the ${TITLE[r.mode]} request?`, { confirmLabel: 'Withdraw' }))) return;
    run(async () => {
      try { await rpc('accounting', 'deployment_withdraw', { p_id: r.id }); toast.success('Withdrawn'); load(); }
      catch (err: any) { toast.error('Couldn’t withdraw it', { detail: err.message }); }
    });
  };

  return (
    <div className="card stack">
      <div>
        <h3>Where your company runs</h3>
        <p className="muted small">You are on <strong>{TITLE[data.current]}</strong>. Only SaaS is self-serve. The other options are set up by the
          Get-ly team by hand after a conversation, so choosing one sends a request; it does not move anything.</p>
      </div>
      <div className="table-wrap">
        <table>
          <tbody>
            {MODES.map((m) => (
              <tr key={m.key}>
                <td><strong>{m.title}</strong><div className="muted small">{m.line}</div></td>
                <td className="num">
                  {m.key === data.current ? <span className="badge active">In use</span>
                    : m.key === 'saas' ? null
                      : <button type="button" className="ghost small" disabled={busy || !!open} onClick={() => setPick(m.key)}
                          title={open ? 'You already have an open request' : undefined}>Ask the Get-ly team</button>}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {pick && pick !== 'saas' && (
        <form className="stack" onSubmit={send}>
          <h4 style={{ margin: 0 }}>Request: {TITLE[pick]}</h4>
          {FIELDS.map((f) => (
            <label key={f.key}>{f.label}
              <input type="text" maxLength={200} placeholder={f.hint} value={details[f.key] || ''}
                onChange={(e) => setDetails({ ...details, [f.key]: e.target.value })} />
            </label>
          ))}
          <label>Anything else we should know
            <textarea maxLength={2000} rows={3} value={note} onChange={(e) => setNote(e.target.value)} />
          </label>
          <div className="actions">
            <button type="submit" disabled={busy}>Send request</button>
            <button type="button" className="ghost" onClick={() => setPick(null)}>Cancel</button>
          </div>
        </form>
      )}

      {data.requests.length > 0 && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Request</th><th>Status</th><th>Sent</th><th /></tr></thead>
            <tbody>
              {data.requests.map((r) => (
                <tr key={r.id}>
                  <td>{TITLE[r.mode]}
                    {Object.keys(r.details || {}).length > 0 && <div className="muted small">{Object.values(r.details).join(' · ')}</div>}
                    {r.team_note && <div className="small">Get-ly team: {r.team_note}</div>}
                    {r.build && <div className="muted small">Your build: {r.build.status}, last check-in {new Date(r.build.last_seen).toLocaleString()}</div>}
                  </td>
                  <td><span className={`badge ${STATUS[r.status].cls}`}>{STATUS[r.status].label}</span></td>
                  <td className="small">{new Date(r.requested_at).toLocaleDateString()}<div className="muted">{r.requested_by}</div></td>
                  <td>{['requested', 'in_review', 'planned'].includes(r.status) &&
                    <button type="button" className="link small" disabled={busy} onClick={() => withdraw(r)}>Withdraw</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
