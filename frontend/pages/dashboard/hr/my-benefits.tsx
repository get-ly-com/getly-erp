import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { confirmDialog } from '@/components/ConfirmDialog';

// My benefits (employee self service, linked from My work on Today): open enrolment windows I can join,
// my choices and their cost per pay period, and my dependants.
export default function MyBenefits() {
  return <AppShell><MyBenefitsApp /></AppShell>;
}

const TIER_LABEL: Record<string, string> = {
  employee: 'Just me', employee_spouse: 'Me + spouse or partner', employee_children: 'Me + children', family: 'Family'
};
const STATUS: Record<string, string> = { pending: 'Waiting for HR', approved: 'Approved', rejected: 'Not approved' };
const REL: [string, string][] = [['spouse', 'Spouse'], ['partner', 'Partner'], ['child', 'Child'], ['parent', 'Parent'], ['other', 'Other']];

type Tier = { tier: string; employee_cost: number; employer_cost: number };
type Win = { id: string; name: string; closes_on: string; coverage_starts: string; waived: boolean; tiers: Tier[];
  plan: { id: string; name: string; kind: string; provider: string | null; description: string | null; max_dependants: number | null } };
type Data = {
  employee: boolean; currency?: string; windows?: Win[]; monthly_cost?: number;
  enrolments?: { id: string; window_id: string | null; plan: string; tier: string | null; status: string; coverage_start: string; employee_cost: number; dependants: string[] }[];
  dependants?: { id: string; name: string; relationship: string; birth_date: string | null }[];
};

function MyBenefitsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [choose, setChoose] = useState<{ win: Win; tier: string; deps: string[] } | null>(null);
  const [dep, setDep] = useState<{ name: string; relationship: string; birth_date: string } | null>(null);
  const [busy, setBusy] = useState(false);

  const load = async () => {
    try { setData(await rpc<Data>('comp', 'my_benefits')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const run = async (fn: () => Promise<any>, done: string) => {
    setBusy(true);
    try { await fn(); toast.success(done); await load(); return true; }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); return false; }
    finally { setBusy(false); }
  };

  if (!data) return <div className="stack">{error ? <ErrorNotice title="Could not load your benefits" message={error} onRetry={load} /> : <SkeletonTable rows={3} columns={3} />}</div>;
  if (!data.employee) return <div className="card"><EmptyState icon="team" title="No employee record" line="Benefits show here once HR links your login to your employee record." /></div>;

  const cur = data.currency;
  const windows = data.windows || [];
  const enrolments = data.enrolments || [];
  const dependants = data.dependants || [];
  const live = (w: Win) => enrolments.find((e) => e.window_id === w.id && e.status !== 'rejected');

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>My benefits</h1>
          <p className="muted">Plans you can join now, what you have chosen and what it costs you each pay period (monthly).</p>
        </div>
        <button onClick={() => setDep({ name: '', relationship: 'child', birth_date: '' })}>Add a dependant</button>
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">You pay each month</div><div className="stat-value">{money(data.monthly_cost || 0, cur)}</div><div className="muted small">approved plans</div></div>
        <div className="card"><div className="stat-label">Open to join</div><div className="stat-value">{windows.length}</div></div>
      </div>

      <h2>Open enrolment</h2>
      {windows.length === 0 ? (
        <div className="card"><EmptyState compact icon="leave" title="Nothing open right now" line="HR will open enrolment when you can join or change a plan." /></div>
      ) : windows.map((w) => {
        const mine = live(w);
        return (
          <section key={w.id} className="card stack" aria-label={w.plan.name}>
            <div>
              <h3 style={{ margin: 0 }}>{w.plan.name}{w.plan.provider ? <span className="muted"> · {w.plan.provider}</span> : null}</h3>
              <p className="muted small" style={{ margin: 0 }}>Choose by {formatDate(w.closes_on)} · cover starts {formatDate(w.coverage_starts)}</p>
              {w.plan.description && <p className="small">{w.plan.description}</p>}
            </div>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Cover</th><th className="num">You pay / month</th><th className="num">Company pays / month</th></tr></thead>
                <tbody>{w.tiers.map((t) => <tr key={t.tier}><td>{TIER_LABEL[t.tier]}</td><td className="num">{money(t.employee_cost, cur)}</td><td className="num">{money(t.employer_cost, cur)}</td></tr>)}</tbody>
              </table>
            </div>
            <p className="small" style={{ margin: 0 }}>
              {mine ? <>Your choice: <strong>{mine.tier ? TIER_LABEL[mine.tier] : ''}</strong> · {STATUS[mine.status]}</> : w.waived ? 'You opted out of this plan.' : 'You have not chosen yet.'}
            </p>
            {mine?.status !== 'approved' && (
              <div className="actions">
                <button className="primary" disabled={busy} onClick={() => setChoose({ win: w, tier: mine?.tier || w.tiers[0]?.tier || 'employee', deps: [] })}>{mine ? 'Change my choice' : 'Enrol'}</button>
                {!w.waived && <button className="ghost" disabled={busy} onClick={async () => { if ((await confirmDialog(`Opt out of ${w.plan.name}?`))) run(() => rpc('comp', 'my_waive', { p_window: w.id, p_reason: null }), 'You opted out'); }}>Opt out</button>}
              </div>
            )}
          </section>
        );
      })}

      <h2>My plans</h2>
      <div className="card table-wrap">
        {enrolments.length === 0 ? <EmptyState compact icon="team" title="No plans yet" line="Plans you enrol in show here." /> : (
          <table>
            <thead><tr><th>Plan</th><th>Cover</th><th>Who is covered</th><th>Starts</th><th className="num">You pay / month</th><th>Status</th></tr></thead>
            <tbody>
              {enrolments.map((e) => (
                <tr key={e.id}>
                  <td>{e.plan}</td><td>{e.tier ? TIER_LABEL[e.tier] : '—'}</td>
                  <td className="small">{['You', ...e.dependants].join(', ')}</td>
                  <td>{formatDate(e.coverage_start)}</td>
                  <td className="num">{money(e.employee_cost, cur)}</td>
                  <td><span className={`badge ${e.status === 'approved' ? 'done' : e.status === 'rejected' ? 'closed' : 'overdue'}`}>{STATUS[e.status] || e.status}</span></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      <h2>My dependants</h2>
      <div className="card">
        {dependants.length === 0 ? <p className="muted small">No dependants added. Add your spouse, partner or children to cover them on a plan.</p> : (
          <ul>{dependants.map((d) => <li key={d.id}>{d.name} <span className="muted small">{d.relationship}{d.birth_date ? ` · born ${formatDate(d.birth_date)}` : ''}</span></li>)}</ul>
        )}
      </div>

      {choose && (
        <Modal title={`Enrol in ${choose.win.plan.name}`} onClose={() => setChoose(null)}>
          <form className="stack" onSubmit={(e) => { e.preventDefault(); run(() => rpc('comp', 'my_enrol', { p_window: choose.win.id, p_tier: choose.tier, p_dependants: choose.tier === 'employee' ? [] : choose.deps }), 'Sent to HR for approval').then((ok) => ok && setChoose(null)); }}>
            <fieldset>
              <legend>Who do you want covered?</legend>
              {choose.win.tiers.map((t) => (
                <label key={t.tier} style={{ display: 'flex', gap: 8 }}>
                  <input type="radio" name="tier" checked={choose.tier === t.tier} onChange={() => setChoose({ ...choose, tier: t.tier })} />
                  {TIER_LABEL[t.tier]} · {money(t.employee_cost, cur)} a month from you
                </label>
              ))}
            </fieldset>
            {choose.tier !== 'employee' && (
              <fieldset>
                <legend>Dependants on this plan{choose.win.plan.max_dependants != null ? ` (up to ${choose.win.plan.max_dependants})` : ''}</legend>
                {dependants.length === 0 && <p className="muted small">Add a dependant first.</p>}
                {dependants.map((d) => (
                  <label key={d.id} style={{ display: 'flex', gap: 8 }}>
                    <input type="checkbox" checked={choose.deps.includes(d.id)} onChange={(e) => setChoose({ ...choose, deps: e.target.checked ? [...choose.deps, d.id] : choose.deps.filter((x) => x !== d.id) })} />
                    {d.name} <span className="muted small">{d.relationship}</span>
                  </label>
                ))}
                <button type="button" className="ghost small" onClick={() => setDep({ name: '', relationship: 'child', birth_date: '' })}>Add a dependant</button>
              </fieldset>
            )}
            <div className="form-actions"><button type="button" onClick={() => setChoose(null)}>Cancel</button><button className="primary" disabled={busy}>Send to HR</button></div>
          </form>
        </Modal>
      )}

      {dep && (
        <Modal title="Add a dependant" onClose={() => setDep(null)}>
          <form className="stack" onSubmit={(e) => { e.preventDefault(); run(() => rpc('comp', 'my_dependant_save', { p_data: dep }), 'Dependant added').then((ok) => ok && setDep(null)); }}>
            <label>Full name<input required maxLength={100} value={dep.name} onChange={(e) => setDep({ ...dep, name: e.target.value })} /></label>
            <label>Relationship
              <select value={dep.relationship} onChange={(e) => setDep({ ...dep, relationship: e.target.value })}>{REL.map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select>
            </label>
            <label>Date of birth<input type="date" value={dep.birth_date} onChange={(e) => setDep({ ...dep, birth_date: e.target.value })} /></label>
            <div className="form-actions"><button type="button" onClick={() => setDep(null)}>Cancel</button><button className="primary" disabled={busy}>Add</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
