import { FormEvent, useCallback, useEffect, useRef, useState } from 'react';
import { StatusPill } from '@/components/AccountingKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { Banner, errorText } from '@/components/admin/AdminKit';
import {
  Erasures, LifecycleOverview, LifecycleState, POLICY_LIMITS, Policy, STATES, STATE_LABEL, STATE_LINE, allowedMoves,
  lifecycleApi, moveWarning, policyProblems, retentionLines, sameName, setStateProblems, shortDate
} from '@/lib/companyLifecycle';

const PILL: Record<LifecycleState, string> = { trial: 'partial', active: 'paid', past_due: 'overdue', suspended: 'overdue', export_window: 'draft', deleted: 'inactive' };
type Target = { tenant_id: string; company: string; state: LifecycleState };

// How many companies are in each state, companies that need attention (deletion requests first), changing a company's
// state with a reason, how long data is kept, erasing closed companies, and the history. Admin + two-step sign-in.
export default function CompanyLifecycle() {
  const [data, setData] = useState<LifecycleOverview | null>(null);
  const [erasures, setErasures] = useState<Erasures | null>(null);
  const [error, setError] = useState('');
  const [query, setQuery] = useState('');
  const [searched, setSearched] = useState('');
  const [target, setTarget] = useState<Target | null>(null);
  const [editPolicy, setEditPolicy] = useState(false);
  const [erasing, setErasing] = useState<{ tenant_id: string; company: string } | null>(null);
  const seq = useRef(0);

  const load = useCallback(async (q = '') => {
    const mine = ++seq.current;
    try {
      const [d, e] = await Promise.all([lifecycleApi.overview(q), lifecycleApi.erasures()]);
      if (mine === seq.current) { setData(d); setErasures(e); setSearched(q); setError(''); }
    } catch (err) { if (mine === seq.current) setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  if (error && !data) return <ErrorNotice message={error} onRetry={() => load(query)} />;
  if (!data || !erasures) return <SkeletonTable rows={5} />;
  const total = Object.values(data.counts).reduce((s, n) => s + (n || 0), 0);

  return (
    <div className="stack">
      {error && <ErrorNotice message={error} onRetry={() => load(query)} />}
      <div className="card stack">
        <div>
          <h2>Companies by state</h2>
          <p className="muted small" style={{ margin: 0 }}>Every company, live and test. Companies nobody has moved are counted as Active.</p>
        </div>
        <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
          {STATES.map((s) => (
            <div key={s} style={{ minWidth: 120 }}>
              <div className="muted small">{STATE_LABEL[s]}</div>
              <strong style={{ fontSize: 20 }}>{(data.counts[s] || 0).toLocaleString()}</strong>
            </div>
          ))}
        </div>
        {total === 0 && <p className="muted small" style={{ margin: 0 }}>No companies yet.</p>}
        <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>{data.readiness.map((r) => <li key={r}>{r}</li>)}</ul>
      </div>

      <div className="card stack">
        <h2>Needs attention</h2>
        {data.companies.length === 0
          ? <EmptyState icon="inbox" compact tone="done" title="Every company is active" line="No trials, overdue payments, suspensions, closures or deletion requests." />
          : (
            <div className="table-wrap">
              <table className="table">
                <thead><tr><th scope="col">Company</th><th scope="col">State</th><th scope="col">Next step</th><th scope="col">Reason</th><th scope="col" /></tr></thead>
                <tbody>
                  {data.companies.map((c) => (
                    <tr key={c.tenant_id}>
                      <td>{c.company}{c.environment === 'test' && <span className="muted small"> · test</span>}
                        {c.deletion_due_at && <div className="small" style={{ color: 'var(--danger)' }}>Owner asked for deletion: closes {shortDate(c.deletion_due_at)}{c.deletion_reason ? ` (“${c.deletion_reason}”)` : ''}</div>}</td>
                      <td><StatusPill status={PILL[c.state]} label={STATE_LABEL[c.state]} /><div className="muted small">since {shortDate(c.since)}</div></td>
                      <td className="small">{c.next_step_at ? shortDate(c.next_step_at) : 'None'}</td>
                      <td className="small">{c.reason || 'None given'}</td>
                      <td><button type="button" className="small ghost" onClick={() => setTarget(c)}>Change state</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        <form style={{ display: 'flex', gap: 8, alignItems: 'flex-end', flexWrap: 'wrap' }} onSubmit={(e) => { e.preventDefault(); load(query); }} role="search">
          <label htmlFor="lc-search">Find a company<input id="lc-search" value={query} onChange={(e) => setQuery(e.target.value)} /></label>
          <button type="submit" className="ghost">Search</button>
        </form>
        {searched && data.search.length === 0 && <p className="muted small">No company matches.</p>}
        {data.search.length > 0 && (
          <ul className="stack" style={{ margin: 0, paddingLeft: 18 }}>
            {data.search.map((s) => (
              <li key={s.tenant_id}>{s.company}{s.environment === 'test' && <span className="muted small"> · test</span>} <span className="muted small">· {STATE_LABEL[s.state]}</span>{' '}
                <button type="button" className="small ghost" onClick={() => setTarget(s)}>Change state</button></li>
            ))}
          </ul>
        )}
      </div>

      <div className="card stack">
        <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
          <h2>How long things last</h2>
          <button type="button" className="small ghost" onClick={() => setEditPolicy(true)}>Edit rules</button>
        </div>
        <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>{retentionLines(data.policy).map((l) => <li key={l}>{l}</li>)}</ul>
      </div>

      <div className="card stack">
        <h2>Getting a company's data out</h2>
        <p className="muted small" style={{ margin: 0 }}>You cannot export a company's data from here. Only that company's own owner or admins may export it, and they can still do so while the company is read-only or in the export window.</p>
        <Banner tone="warn">The company's own full export screen is not in this version of the app yet. Help the company get its data out before you close it.</Banner>
      </div>

      <div className="card stack">
        <h2>Erase closed companies</h2>
        <p className="muted small" style={{ margin: 0 }}>
          Erasing removes every row of the company's own data. ErpJoy's contracts, invoices and the history below are kept, and the company stays listed as “Erased company”.
          It cannot be undone. {erasures.erase_enabled ? '' : 'Erasing is switched off. Turn it on under Edit rules.'}
        </p>
        {erasures.due.length === 0
          ? <EmptyState icon="inbox" compact title="No closed companies waiting" line="Companies appear here when they are closed and not yet erased." />
          : (
            <ul className="stack" style={{ margin: 0, paddingLeft: 18 }}>
              {erasures.due.map((d) => (
                <li key={d.tenant_id}>{d.company} <span className="muted small">· closed {shortDate(d.closed_since)} · {d.can_erase_now ? 'can be erased now' : `can be erased from ${shortDate(d.erase_from)}`}</span>{' '}
                  <button type="button" className="small ghost" disabled={!erasures.erase_enabled || !d.can_erase_now} onClick={() => setErasing(d)}>Erase…</button></li>
              ))}
            </ul>
          )}
        {erasures.erasures.length > 0 && (
          <div className="table-wrap">
            <table className="table">
              <thead><tr><th scope="col">Company</th><th scope="col">Status</th><th scope="col">Rows erased</th><th scope="col">Asked</th></tr></thead>
              <tbody>
                {erasures.erasures.map((e) => (
                  <tr key={e.id}>
                    <td>{e.company}</td>
                    <td><StatusPill status={e.status === 'done' ? 'paid' : e.status === 'failed' ? 'overdue' : 'partial'} label={e.status} />{e.problem && <div className="muted small">{e.problem}</div>}</td>
                    <td className="small">{e.rows_erased === null ? 'Not started' : e.rows_erased.toLocaleString()}{e.rows_left ? ` (${e.rows_left.toLocaleString()} left)` : ''}</td>
                    <td className="small">{shortDate(e.requested_at)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      <div className="card stack">
        <h2>Recent changes</h2>
        {data.events.length === 0
          ? <EmptyState icon="inbox" compact title="No state changes yet" line="Every change is listed here with who made it and why." />
          : (
            <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
              {data.events.map((e, i) => (
                <li key={`${e.tenant_id}-${e.at}-${i}`}>{shortDate(e.at)}: {e.company}: {STATE_LABEL[e.from]} → {STATE_LABEL[e.to]} <span className="muted">({e.actor_type === 'system' ? 'automatic' : 'by a person'}{e.reason ? `: ${e.reason}` : ''})</span></li>
              ))}
            </ul>
          )}
      </div>

      {target && <SetState target={target} onClose={() => setTarget(null)} onSaved={async () => { setTarget(null); await load(query); }} />}
      {editPolicy && <EditPolicy policy={data.policy} onClose={() => setEditPolicy(false)} onSaved={async () => { setEditPolicy(false); await load(query); }} />}
      {erasing && <EraseDialog target={erasing} onClose={() => setErasing(null)} onSaved={async () => { setErasing(null); await load(query); }} />}
    </div>
  );
}

function SetState({ target, onClose, onSaved }: { target: Target; onClose: () => void; onSaved: () => Promise<void> }) {
  const moves = allowedMoves(target.state);
  const [state, setState] = useState<string>(moves[0] || '');
  const [reason, setReason] = useState('');
  const [errors, setErrors] = useState<Record<string, string> | null>(null);
  const [busy, setBusy] = useState(false);
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    const p = setStateProblems(target.state, state, reason);
    setErrors(p);
    if (p) return;
    const warning = moveWarning(state as LifecycleState, target.company);
    if (warning && !(await confirmDialog(warning, { confirmLabel: 'Change state' }))) return;
    setBusy(true);
    try { await lifecycleApi.setState(target.tenant_id, state, reason); toast.success(`${target.company} is now ${STATE_LABEL[state as LifecycleState]}.`); await onSaved(); }
    catch (err) { setErrors({ form: errorText(err) }); } finally { setBusy(false); }
  };
  return (
    <Modal title={`Change state: ${target.company}`} onClose={onClose}>
      <form className="stack" onSubmit={submit} noValidate>
        <p className="small" style={{ margin: 0 }}>Now: <strong>{STATE_LABEL[target.state]}</strong>. Closing is only possible from the export window. The company is not told automatically, so tell its owner yourself.</p>
        <label htmlFor="lc-state">New state
          <select id="lc-state" value={state} onChange={(e) => setState(e.target.value)} aria-invalid={errors?.state ? true : undefined}>
            {moves.map((m) => <option key={m} value={m}>{STATE_LABEL[m]}</option>)}
          </select>
          {state && <span className="muted small">{STATE_LINE[state as LifecycleState]}</span>}
          {errors?.state && <span className="small" style={{ color: 'var(--danger)' }}>{errors.state}</span>}
        </label>
        <label htmlFor="lc-reason">Reason (kept in the history)
          <textarea id="lc-reason" rows={3} value={reason} onChange={(e) => setReason(e.target.value)} aria-invalid={errors?.reason ? true : undefined} />
          {errors?.reason && <span className="small" style={{ color: 'var(--danger)' }}>{errors.reason}</span>}
        </label>
        {errors?.form && <p role="alert" className="small" style={{ color: 'var(--danger)', margin: 0 }}>{errors.form}</p>}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy || !moves.length}>{busy ? 'Saving…' : 'Change state'}</button>
        </div>
      </form>
    </Modal>
  );
}

function EditPolicy({ policy, onClose, onSaved }: { policy: Policy; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState<Record<string, string>>(() => Object.fromEntries(Object.keys(POLICY_LIMITS).map((k) => [k, String((policy as any)[k])])));
  const [auto, setAuto] = useState(!!policy.auto_advance);
  const [erase, setErase] = useState(!!policy.erase_enabled);
  const [errors, setErrors] = useState<Record<string, string> | null>(null);
  const [busy, setBusy] = useState(false);
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    const p = policyProblems(form);
    setErrors(p);
    if (p) { document.getElementById(`lc-p-${Object.keys(p)[0]}`)?.focus(); return; }
    if (auto && !policy.auto_advance && !(await confirmDialog('Move companies on by date automatically? Companies past their date can become read-only or closed without anyone pressing a button.', { confirmLabel: 'Turn on' }))) return;
    if (erase && !policy.erase_enabled && !(await confirmDialog('Allow erasing closed companies? Erased data cannot be brought back. Try it on a test company first.', { confirmLabel: 'Allow erasing' }))) return;
    setBusy(true);
    try {
      await lifecycleApi.setPolicy({ ...Object.fromEntries(Object.entries(form).map(([k, v]) => [k, Number(v)])), auto_advance: auto, erase_enabled: erase });
      toast.success('Rules saved.');
      await onSaved();
    } catch (err) { setErrors({ form: errorText(err) }); } finally { setBusy(false); }
  };
  return (
    <Modal title="Rules" onClose={onClose}>
      <form className="stack" onSubmit={submit} noValidate>
        {Object.entries(POLICY_LIMITS).map(([key, [min, max, label]]) => (
          <label key={key} htmlFor={`lc-p-${key}`}>{label} (days, {min}-{max})
            <input id={`lc-p-${key}`} inputMode="numeric" value={form[key]} onChange={(e) => setForm({ ...form, [key]: e.target.value })}
              aria-invalid={errors?.[key] ? true : undefined} />
            {errors?.[key] && <span className="small" style={{ color: 'var(--danger)' }}>{errors[key]}</span>}
          </label>
        ))}
        <label htmlFor="lc-auto" style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
          <input id="lc-auto" type="checkbox" checked={auto} onChange={(e) => setAuto(e.target.checked)} /> Move companies on by date automatically (trial → overdue → suspended → export window → closed)
        </label>
        <label htmlFor="lc-erase" style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
          <input id="lc-erase" type="checkbox" checked={erase} onChange={(e) => setErase(e.target.checked)} /> Allow erasing closed companies from this screen
        </label>
        {errors?.form && <p role="alert" className="small" style={{ color: 'var(--danger)', margin: 0 }}>{errors.form}</p>}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save rules'}</button>
        </div>
      </form>
    </Modal>
  );
}

function EraseDialog({ target, onClose, onSaved }: { target: { tenant_id: string; company: string }; onClose: () => void; onSaved: () => Promise<void> }) {
  const [typed, setTyped] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!sameName(typed, target.company)) { setError('Type the company name exactly as shown.'); return; }
    setBusy(true);
    try { await lifecycleApi.erase(target.tenant_id, typed); toast.success('Erase asked for. It runs in the background; the list on this page shows when it is done.'); await onSaved(); }
    catch (err) { setError(errorText(err)); } finally { setBusy(false); }
  };
  return (
    <Modal title={`Erase ${target.company}`} onClose={onClose}>
      <form className="stack" onSubmit={submit} noValidate>
        <p className="small" style={{ margin: 0 }}>Every row of this company's own data will be erased. This cannot be undone.</p>
        <label htmlFor="lc-erase-name">Type <strong>{target.company}</strong> to confirm
          <input id="lc-erase-name" value={typed} autoComplete="off" onChange={(e) => { setTyped(e.target.value); setError(''); }} aria-invalid={error ? true : undefined} />
        </label>
        {error && <p role="alert" className="small" style={{ color: 'var(--danger)', margin: 0 }}>{error}</p>}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" style={{ background: 'var(--danger)' }} disabled={busy}>{busy ? 'Sending…' : 'Erase data'}</button>
        </div>
      </form>
    </Modal>
  );
}
