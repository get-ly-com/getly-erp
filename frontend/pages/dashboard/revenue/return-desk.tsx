import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import RevenueNav from '@/components/RevenueNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { cur, day, errorText } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';

// Return desk (migration 8220): where each return is on its way back, the inspection, the restocking fee with its
// reason, and refunds by rule. The returns themselves are raised on the Returns page.

export default function ReturnDesk() {
  return <AppShell><DeskApp /></AppShell>;
}

type Step = { id: string; step: string; carrier: string | null; tracking_no: string | null; note: string | null; happened_at: string };
type Fee = { fee: number; value: number; refund: number; group: string; days: number; why: string };
type Inspection = { outcome: 'pass' | 'partial' | 'fail'; notes: string | null; fee: number; auto_refunded: boolean; inspected_at: string };
type Row = { id: string; ref: string; status: string; reason: string; requested_on: string; received_on: string | null; customer: string;
  currency: string; fee: Fee; last_step: Step | null; steps: Step[]; inspection: Inspection | null };
type Policy = { fee_pct: number; fee_min: number; fee_groups: string[]; free_days: number; partial_extra_pct: number;
  auto_refund: boolean; auto_refund_max: number };

const STEPS: Record<string, string> = { label_sent: 'Return label sent', collected: 'Collected', in_transit: 'On the way', arrived: 'Arrived', note: 'Note' };
const OUTCOME: Record<string, [string, string]> = { pass: ['posted', 'Passed'], partial: ['pending', 'Part pass'], fail: ['cancelled', 'Failed'] };
const GROUPS = ['Changed mind or fit', 'Wrong item', 'Damaged or faulty', 'Not as described', 'Late or missing', 'Billing or price error', 'No reason given', 'Other'];

function DeskApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<{ policy: Policy; returns: Row[] } | null>(null);
  const [error, setError] = useState('');
  const [tracking, setTracking] = useState<Row | null>(null);
  const [inspecting, setInspecting] = useState<Row | null>(null);
  const [policyOpen, setPolicyOpen] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc('revenue', 'rd_list')); setError(''); } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const refund = (x: Row) => run(async () => {
    try {
      const res = await rpc<{ amount: number }>('revenue', 'rd_credit', { p_return: x.id });
      toast.success('Refund issued', { detail: `${x.ref}: credit note for ${cur(res.amount, x.currency)}` });
      await load();
    } catch (err) { toast.error('That didn’t work', { detail: errorText(err) }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Return desk</h1>
        <p className="muted">Track goods on their way back, check them when they arrive, and refund by your rules, less any restocking fee.</p>
      </div>
      {canEdit && <button onClick={() => setPolicyOpen(true)}>Return policy</button>}
    </div>
  );

  if (error && !data) return <div className="stack"><RevenueNav />{head}<ErrorNotice title="The return desk didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><RevenueNav />{head}<SkeletonTable rows={4} columns={6} /></div>;

  const onWay = data.returns.filter((x) => x.status === 'requested').length;
  const toCheck = data.returns.filter((x) => x.status === 'received' && !x.inspection).length;
  const toRefund = data.returns.filter((x) => x.status === 'received' && x.inspection && x.inspection.outcome !== 'fail').length;
  const p = data.policy;

  return (
    <div className="stack">
      <RevenueNav />
      {head}
      <div className="stats">
        <div className="card"><div className="stat-label">Coming back</div><div className="stat-value">{onWay}</div><span className="muted">not received yet</span></div>
        <div className="card"><div className="stat-label">To inspect</div><div className="stat-value">{toCheck}</div><span className="muted">received, not checked</span></div>
        <div className="card"><div className="stat-label">To refund</div><div className="stat-value">{toRefund}</div><span className="muted">checked, waiting for a person</span></div>
        <div className="card"><div className="stat-label">Restocking fee</div><div className="stat-value">{Number(p.fee_pct) > 0 ? `${p.fee_pct}%` : 'Off'}</div>
          <span className="muted">{p.auto_refund ? `automatic refunds up to ${p.auto_refund_max}` : 'automatic refunds off'}</span></div>
      </div>
      {data.returns.length === 0 ? (
        <div className="card"><EmptyState icon="quote" title="No returns on the desk" line="Returns raised on the Returns page show up here to track, inspect and refund." action={{ label: 'Go to returns', href: '/dashboard/revenue/returns' }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Return</th><th>Customer</th><th>Where it is</th><th>Inspection</th><th className="num">Fee</th><th className="num">Refund</th><th /></tr></thead>
            <tbody>
              {data.returns.map((x) => {
                const [cls, label] = x.inspection ? OUTCOME[x.inspection.outcome] : ['', ''];
                return (
                  <tr key={x.id}>
                    <td><strong>{x.ref}</strong><span className="muted small" style={{ display: 'block' }}>{day(x.requested_on)}</span></td>
                    <td className="wrap">{x.customer}<span className="muted small" style={{ display: 'block' }}>{x.reason}</span></td>
                    <td className="wrap">
                      {x.status === 'credited' ? 'Refunded' : x.status === 'received' ? `Received ${day(x.received_on)}` : x.last_step ? STEPS[x.last_step.step] : <span className="muted">No updates yet</span>}
                      {x.last_step?.tracking_no && x.status === 'requested' && <span className="muted small" style={{ display: 'block' }}>{x.last_step.carrier} {x.last_step.tracking_no}</span>}
                    </td>
                    <td>{x.inspection ? <span className={`badge ${cls}`}>{label}{x.inspection.auto_refunded ? ', auto refunded' : ''}</span> : <span className="muted">Not yet</span>}</td>
                    <td className="num" title={x.fee.why}>{cur(x.fee.fee, x.currency)}<span className="muted small" style={{ display: 'block' }}>Why? {x.fee.why}</span></td>
                    <td className="num">{cur(x.fee.refund, x.currency)}</td>
                    <td>
                      {canEdit && (
                        <div className="row-actions">
                          {x.status === 'requested' && <button className="small" disabled={busy} onClick={() => setTracking(x)}>Update tracking</button>}
                          {x.status === 'received' && <button className="small" disabled={busy} onClick={() => setInspecting(x)}>{x.inspection ? 'Re-inspect' : 'Inspect'}</button>}
                          {x.status === 'received' && x.inspection && x.inspection.outcome !== 'fail' && (
                            <button className="small primary" disabled={busy} onClick={() => refund(x)}>Refund {cur(x.fee.refund, x.currency)}</button>
                          )}
                        </div>
                      )}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      {tracking && <TrackModal row={tracking} onClose={() => setTracking(null)} onDone={async () => { setTracking(null); toast.success('Tracking updated'); await load(); }} />}
      {inspecting && <InspectModal row={inspecting} onClose={() => setInspecting(null)} onDone={async (msg) => { setInspecting(null); toast.success('Inspection saved', { detail: msg }); await load(); }} />}
      {policyOpen && <PolicyModal policy={p} onClose={() => setPolicyOpen(false)} onDone={async () => { setPolicyOpen(false); toast.success('Return policy saved'); await load(); }} />}
    </div>
  );
}

function TrackModal({ row, onClose, onDone }: { row: Row; onClose: () => void; onDone: () => void }) {
  const [step, setStep] = useState('label_sent');
  const [carrier, setCarrier] = useState(row.last_step?.carrier || '');
  const [trackingNo, setTrackingNo] = useState(row.last_step?.tracking_no || '');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    run(async () => {
      try { await rpc('revenue', 'rd_track', { p_return: row.id, p_data: { step, carrier, tracking_no: trackingNo, note } }); onDone(); }
      catch (err) { setError(errorText(err)); }
    });
  };
  return (
    <Modal title={`Where is ${row.ref}?`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>What happened<select value={step} onChange={(e) => setStep(e.target.value)}>{Object.entries(STEPS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Carrier<input maxLength={80} placeholder="Aramex, DHL, own driver" value={carrier} onChange={(e) => setCarrier(e.target.value)} /></label>
          <label>Tracking number<input maxLength={80} value={trackingNo} onChange={(e) => setTrackingNo(e.target.value)} /></label>
          <label>Note<input maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} /></label>
        </div>
        {row.steps.length > 0 && (
          <ul className="muted small" style={{ marginTop: 'var(--s-3)' }}>
            {row.steps.map((s) => <li key={s.id}>{day(s.happened_at)}: {STEPS[s.step]}{s.tracking_no ? ` · ${s.carrier || ''} ${s.tracking_no}` : ''}{s.note ? ` · ${s.note}` : ''}</li>)}
          </ul>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Add update'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

const CHECKS: [string, string][] = [['packaging_ok', 'Packaging in good order'], ['complete_ok', 'All parts and accessories there'], ['working_ok', 'Works as it should'], ['matches_ok', 'Matches what we sold']];

function InspectModal({ row, onClose, onDone }: { row: Row; onClose: () => void; onDone: (msg: string) => void }) {
  const [checks, setChecks] = useState<Record<string, boolean>>({ packaging_ok: true, complete_ok: true, working_ok: true, matches_ok: true });
  const [notes, setNotes] = useState(row.inspection?.notes || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  // Suggested outcome by rule: all ticked = pass; goods wrong or not working = fail; otherwise part pass
  const suggested = Object.values(checks).every(Boolean) ? 'pass' : !checks.working_ok || !checks.matches_ok ? 'fail' : 'partial';
  const [outcome, setOutcome] = useState<string>('');
  const chosen = outcome || suggested;
  const submit = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    run(async () => {
      try {
        const res = await rpc<{ why: string }>('revenue', 'rd_inspect', { p_return: row.id, p_data: { outcome: chosen, notes, ...checks } });
        onDone(res.why);
      } catch (err) { setError(errorText(err)); }
    });
  };
  return (
    <Modal title={`Inspect ${row.ref} from ${row.customer}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="stack" style={{ gap: 'var(--s-2)' }}>
          {CHECKS.map(([k, label]) => (
            <label key={k} className="checkbox"><input type="checkbox" checked={checks[k]} onChange={(e) => setChecks({ ...checks, [k]: e.target.checked })} /> {label}</label>
          ))}
        </div>
        <div className="form-grid" style={{ marginTop: 'var(--s-3)' }}>
          <label>Result<select value={chosen} onChange={(e) => setOutcome(e.target.value)}>
            <option value="pass">Pass: full refund less policy fee</option><option value="partial">Part pass: extra fee for missing bits</option><option value="fail">Fail: no refund</option></select></label>
          <label>Notes<input maxLength={500} placeholder="Scratch on lid, charger missing" value={notes} onChange={(e) => setNotes(e.target.value)} /></label>
        </div>
        <p className="muted small">Suggested: {OUTCOME[suggested][1]}. Why? {suggested === 'pass' ? 'Every check is ticked.' : suggested === 'fail' ? 'The goods do not work or are not what we sold.' : 'Packaging or parts are missing but the goods are right and working.'}</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save inspection'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function PolicyModal({ policy, onClose, onDone }: { policy: Policy; onClose: () => void; onDone: () => void }) {
  const [f, setF] = useState({ fee_pct: String(policy.fee_pct), fee_min: String(policy.fee_min), free_days: String(policy.free_days),
    partial_extra_pct: String(policy.partial_extra_pct), auto_refund_max: String(policy.auto_refund_max) });
  const [groups, setGroups] = useState<string[]>(policy.fee_groups || []);
  const [auto, setAuto] = useState(policy.auto_refund);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof f) => (e: { target: { value: string } }) => setF({ ...f, [k]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    setError('');
    run(async () => {
      try {
        await rpc('revenue', 'rd_policy_save', { p_data: { fee_pct: Number(f.fee_pct), fee_min: Number(f.fee_min), free_days: Number(f.free_days),
          partial_extra_pct: Number(f.partial_extra_pct), auto_refund: auto, auto_refund_max: Number(f.auto_refund_max), fee_groups: groups } });
        onDone();
      } catch (err) { setError(errorText(err)); }
    });
  };
  return (
    <Modal title="Return policy" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Restocking fee (%)<input type="number" min="0" max="50" step="0.5" value={f.fee_pct} onChange={set('fee_pct')} /></label>
          <label>Smallest fee<input type="number" min="0" step="0.01" value={f.fee_min} onChange={set('fee_min')} /></label>
          <label>Free return days after delivery<input type="number" min="0" max="365" value={f.free_days} onChange={set('free_days')} /></label>
          <label>Extra % on a part pass<input type="number" min="0" max="50" step="0.5" value={f.partial_extra_pct} onChange={set('partial_extra_pct')} /></label>
        </div>
        <p className="small" style={{ marginTop: 'var(--s-3)' }}>Charge the fee when the reason is:</p>
        <div className="stack" style={{ gap: 'var(--s-1)' }}>
          {GROUPS.map((g) => (
            <label key={g} className="checkbox"><input type="checkbox" checked={groups.includes(g)} onChange={(e) => setGroups(e.target.checked ? [...groups, g] : groups.filter((x) => x !== g))} /> {g}</label>
          ))}
        </div>
        <div className="form-grid" style={{ marginTop: 'var(--s-3)' }}>
          <label className="checkbox"><input type="checkbox" checked={auto} onChange={(e) => setAuto(e.target.checked)} /> Refund automatically when goods pass inspection</label>
          <label>Automatic refund limit<input type="number" min="0" step="0.01" disabled={!auto} value={f.auto_refund_max} onChange={set('auto_refund_max')} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save policy'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
