import { FormEvent, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Allocations() {
  return <AppShell><AllocationsApp /></AppShell>;
}

type Target = { cost_center_id: string; account_id: string | null; share: number | null };
type Rule = { id: string; name: string; step: number; basis: string; source_mode: string; statistic_id: string | null;
  driver_account_id: string | null; credit_mode: string; offset_account_id: string | null; active: boolean; note: string | null;
  source_accounts: string[]; source_cost_centers: string[]; targets: Target[] };
type Statistic = { id: string; name: string; unit: string | null; values: { cost_center_id: string; month: string; value: number }[] };
type Run = { id: string; rule_id: string; rule: string; period_start: string; period_end: string; amount: number; status: string;
  entry_number: number | null; reversal_number: number | null; created_at: string };
type Account = { id: string; code: string; name: string; type: string };
type CostCenter = { id: string; code: string; name: string; headcount: number };
type Data = { rules: Rule[]; statistics: Statistic[]; runs: Run[]; accounts: Account[]; cost_centers: CostCenter[]; lock_date: string | null };
type Line = { side: string; account_id: string; cost_center_id: string | null; debit: number; credit: number; exact?: number; share_pct?: number };
type Result = { rule_id: string; name: string; step: number; amount: number; lines: Line[]; skipped?: boolean; entry_number?: number };
type Preview = { period_start: string; period_end: string; results: Result[]; already_run: string[] };

const BASIS: Record<string, string> = { fixed: 'Fixed shares', statistic: 'Statistic (e.g. square metres)', headcount: 'Headcount from HR', account: 'Another account\'s activity' };

type Form = { id: string | null; name: string; step: string; basis: string; source_mode: string; source_accounts: string[];
  source_cost_centers: string[]; targets: { cost_center_id: string; account_id: string; share: string }[]; statistic_id: string;
  driver_account_id: string; credit_mode: string; offset_account_id: string; active: boolean; note: string };

const month = () => today().slice(0, 7);

function AllocationsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<Form | null>(null);
  const [period, setPeriod] = useState(month());
  const [scope, setScope] = useState('');
  const [preview, setPreview] = useState<Preview | null>(null);
  const [stat, setStat] = useState<{ id: string; month: string; values: Record<string, string> } | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Data>('accounting', 'allocations_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const accountName = useMemo(() => {
    const m = new Map((data?.accounts || []).map((a) => [a.id, `${a.code} ${a.name}`]));
    return (id: string | null) => (id ? m.get(id) || '?' : '—');
  }, [data]);
  const ccName = useMemo(() => {
    const m = new Map((data?.cost_centers || []).map((c) => [c.id, c.name]));
    return (id: string | null) => (id ? m.get(id) || '?' : 'No cost centre');
  }, [data]);

  const act = (fn: () => Promise<void>) => run(async () => {
    try {
      await fn();
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  });

  const newForm = (): Form => ({ id: null, name: '', step: String((data?.rules.reduce((m, r) => Math.max(m, r.step), 0) || 0) + 1),
    basis: 'fixed', source_mode: 'activity', source_accounts: [], source_cost_centers: [],
    targets: [{ cost_center_id: '', account_id: '', share: '1' }], statistic_id: data?.statistics[0]?.id || '',
    driver_account_id: '', credit_mode: 'reverse', offset_account_id: '', active: true, note: '' });

  const editForm = (r: Rule): Form => ({ id: r.id, name: r.name, step: String(r.step), basis: r.basis, source_mode: r.source_mode,
    source_accounts: r.source_accounts, source_cost_centers: r.source_cost_centers,
    targets: r.targets.map((t) => ({ cost_center_id: t.cost_center_id, account_id: t.account_id || '', share: t.share === null ? '1' : String(Number(t.share)) })),
    statistic_id: r.statistic_id || '', driver_account_id: r.driver_account_id || '', credit_mode: r.credit_mode,
    offset_account_id: r.offset_account_id || '', active: r.active, note: r.note || '' });

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return act(async () => {
      await rpc('accounting', 'save_allocation_rule', {
        p_rule: form.id, p_name: form.name, p_step: Number(form.step), p_basis: form.basis, p_source_mode: form.source_mode,
        p_source_accounts: form.source_accounts, p_source_cost_centers: form.source_cost_centers,
        p_targets: form.targets.map((t) => ({ cost_center_id: t.cost_center_id || null, account_id: t.account_id || null,
          share: form.basis === 'fixed' ? Number(t.share) : null })),
        p_statistic: form.statistic_id || null, p_driver_account: form.driver_account_id || null, p_credit_mode: form.credit_mode,
        p_offset_account: form.offset_account_id || null, p_active: form.active, p_note: form.note
      });
      toast.success(form.id ? 'Rule saved' : 'Rule added');
      setForm(null);
      await load();
    });
  };

  const remove = async (r: Rule) => {
    if (!(await confirmDialog(`Delete the rule "${r.name}"?`))) return;
    return act(async () => {
      await rpc('accounting', 'delete_allocation_rule', { p_rule: r.id });
      toast.success('Rule deleted');
      await load();
    });
  };

  const doPreview = () => act(async () => {
    setPreview(await rpc<Preview>('accounting', 'preview_allocations', { p_month: `${period}-01`, p_rule: scope || null }));
  });

  const doRun = async () => {
    const rerun = !!preview && preview.already_run.length > 0;
    if (rerun && !(await confirmDialog('Some of these rules were already run for this month. Reverse those entries and post again?'))) return;
    return act(async () => {
      const res = await rpc<{ results: Result[] }>('accounting', 'run_allocations', { p_month: `${period}-01`, p_rule: scope || null, p_rerun: rerun });
      const posted = res.results.filter((r) => !r.skipped);
      toast.success(posted.length ? `Posted ${posted.length} allocation ${posted.length === 1 ? 'entry' : 'entries'}` : 'Nothing to allocate',
        { detail: posted.map((r) => `#${r.entry_number} ${r.name}: ${money(r.amount)}`).join(', ') || undefined });
      setPreview(null);
      await load();
    });
  };

  const reverse = async (r: Run) => {
    if (!(await confirmDialog(`Reverse the ${r.rule} allocation for ${formatDate(r.period_start)}? A reversing entry is posted on ${formatDate(r.period_end)}.`))) return;
    return act(async () => {
      await rpc('accounting', 'reverse_allocation_run', { p_run: r.id, p_date: null });
      toast.success('Allocation reversed');
      await load();
    });
  };

  const addStatistic = () => {
    const name = window.prompt('Name of the statistic (e.g. Floor space)');
    if (!name) return;
    const unit = window.prompt('Unit (e.g. m², kWh, hours)', '') || '';
    return act(async () => {
      await rpc('accounting', 'save_statistic', { p_statistic: null, p_name: name, p_unit: unit });
      toast.success('Statistic added');
      await load();
    });
  };

  const openStat = (s: Statistic, m: string) => {
    const values: Record<string, string> = {};
    s.values.filter((v) => v.month.slice(0, 7) === m).forEach((v) => { values[v.cost_center_id] = String(Number(v.value)); });
    setStat({ id: s.id, month: m, values });
  };

  const saveStat = (event: FormEvent) => {
    event.preventDefault();
    if (!stat || !data) return;
    return act(async () => {
      await rpc('accounting', 'set_statistic_values', { p_statistic: stat.id, p_month: `${stat.month}-01`,
        p_values: data.cost_centers.map((c) => ({ cost_center_id: c.id, value: (stat.values[c.id] ?? '') === '' ? null : Number(stat.values[c.id]) })) });
      toast.success('Values saved');
      setStat(null);
      await load();
    });
  };

  const deleteStat = async (s: Statistic) => {
    if (!(await confirmDialog(`Delete the statistic "${s.name}" and all its values?`))) return;
    return act(async () => {
      await rpc('accounting', 'delete_statistic', { p_statistic: s.id });
      toast.success('Statistic deleted');
      await load();
    });
  };

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Allocations didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={4} columns={5} />}</div>;
  }

  const toggle = (list: string[], id: string) => (list.includes(id) ? list.filter((x) => x !== id) : [...list, id]);
  const describe = (r: Rule) => `${r.source_accounts.map(accountName).join(', ')}${r.source_cost_centers.length ? ` on ${r.source_cost_centers.map(ccName).join(', ')}` : ''}`;
  const shareTotal = form ? form.targets.reduce((s, t) => s + (Number(t.share) || 0), 0) : 0;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Cost allocations" line="Spread shared costs such as rent or IT across cost centres each month. Rules run in step order, so a later step can pass on what an earlier step allocated to it.">
        <button onClick={() => setForm(newForm())}>Add rule</button>
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {form && (
        <form className="card" onSubmit={save}>
          <h2>{form.id ? 'Edit rule' : 'Add an allocation rule'}</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={120} placeholder="Office rent" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Step<input required type="number" min="1" max="999" value={form.step} onChange={(e) => setForm({ ...form, step: e.target.value })} /></label>
            <label>Amount to allocate
              <select value={form.source_mode} onChange={(e) => setForm({ ...form, source_mode: e.target.value })}>
                <option value="activity">This month's activity</option>
                <option value="balance">Balance at month end</option>
              </select>
            </label>
            <label>Split by
              <select value={form.basis} onChange={(e) => setForm({ ...form, basis: e.target.value })}>
                {Object.entries(BASIS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            {form.basis === 'statistic' && (
              <label>Statistic
                <select required value={form.statistic_id} onChange={(e) => setForm({ ...form, statistic_id: e.target.value })}>
                  <option value="">Choose…</option>
                  {data.statistics.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
                </select>
              </label>
            )}
            {form.basis === 'account' && (
              <label>Driver account
                <select required value={form.driver_account_id} onChange={(e) => setForm({ ...form, driver_account_id: e.target.value })}>
                  <option value="">Choose…</option>
                  {data.accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
                </select>
              </label>
            )}
            <label>Credit the source by
              <select value={form.credit_mode} onChange={(e) => setForm({ ...form, credit_mode: e.target.value })}>
                <option value="reverse">Reversing it from the source cost centres</option>
                <option value="offset">Posting to an offset account</option>
              </select>
            </label>
            {form.credit_mode === 'offset' && (
              <label>Offset account
                <select required value={form.offset_account_id} onChange={(e) => setForm({ ...form, offset_account_id: e.target.value })}>
                  <option value="">Choose…</option>
                  {data.accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
                </select>
              </label>
            )}
            <label>Active
              <select value={form.active ? 'yes' : 'no'} onChange={(e) => setForm({ ...form, active: e.target.value === 'yes' })}>
                <option value="yes">Yes, include when running all rules</option>
                <option value="no">No, switched off</option>
              </select>
            </label>
            <label>Note<input maxLength={500} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
          </div>

          <h3>Source accounts</h3>
          <div className="report-filters">
            {data.accounts.filter((a) => a.type === 'expense' || form.source_accounts.includes(a.id)).map((a) => (
              <label key={a.id}><input type="checkbox" checked={form.source_accounts.includes(a.id)}
                onChange={() => setForm({ ...form, source_accounts: toggle(form.source_accounts, a.id) })} /> {a.code} {a.name}</label>
            ))}
          </div>
          <h3>Only from these cost centres <span className="muted">(leave empty for all)</span></h3>
          <div className="report-filters">
            {data.cost_centers.map((c) => (
              <label key={c.id}><input type="checkbox" checked={form.source_cost_centers.includes(c.id)}
                onChange={() => setForm({ ...form, source_cost_centers: toggle(form.source_cost_centers, c.id) })} /> {c.name}</label>
            ))}
          </div>

          <h3>Targets</h3>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Cost centre</th><th>Post to account</th>{form.basis === 'fixed' && <th className="num">Share</th>}<th /></tr></thead>
              <tbody>
                {form.targets.map((t, i) => {
                  const set = (patch: Partial<typeof t>) => setForm({ ...form, targets: form.targets.map((x, j) => (j === i ? { ...x, ...patch } : x)) });
                  return (
                    <tr key={i}>
                      <td><select required value={t.cost_center_id} onChange={(e) => set({ cost_center_id: e.target.value })}>
                        <option value="">Choose…</option>
                        {data.cost_centers.map((c) => <option key={c.id} value={c.id}>{c.name}{form.basis === 'headcount' ? ` (${c.headcount} people)` : ''}</option>)}
                      </select></td>
                      <td><select value={t.account_id} onChange={(e) => set({ account_id: e.target.value })}>
                        <option value="">Same as the source account</option>
                        {data.accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
                      </select></td>
                      {form.basis === 'fixed' && (
                        <td className="num"><input required type="number" min="0.000001" step="any" value={t.share} onChange={(e) => set({ share: e.target.value })} />
                          <div className="muted">{shareTotal > 0 ? `${((Number(t.share) || 0) * 100 / shareTotal).toFixed(2)}%` : ''}</div></td>
                      )}
                      <td><button type="button" className="ghost small" onClick={() => setForm({ ...form, targets: form.targets.filter((_, j) => j !== i) })}>Remove</button></td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
          <button type="button" className="ghost small" onClick={() => setForm({ ...form, targets: [...form.targets, { cost_center_id: '', account_id: '', share: '1' }] })}>Add target</button>
          <p className="muted">Shares are relative: 1, 1, 1 splits in thirds; 50, 30, 20 splits by percent. Rounding goes to the last cent so targets always add up to the source.</p>
          <div className="form-actions">
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save</button>
          </div>
        </form>
      )}

      {(() => {
        const d = new Date(); const prev = new Date(d.getFullYear(), d.getMonth() - 1, 1);
        const lastMonth = `${prev.getFullYear()}-${String(prev.getMonth() + 1).padStart(2, '0')}`;
        const active = data.rules.filter((r) => r.active);
        const notRun = active.filter((r) => !data.runs.some((x) => x.rule_id === r.id && x.status === 'posted' && x.period_start.slice(0, 7) === lastMonth));
        const noStats = active.filter((r) => r.basis === 'statistic' && !data.statistics.find((st) => st.id === r.statistic_id)?.values.some((v) => v.month.slice(0, 7) === lastMonth));
        if (!notRun.length && !noStats.length) return null;
        return (
          <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul>
              {notRun.length > 0 && <li><b>{notRun.length}</b> active {notRun.length === 1 ? 'rule hasn’t' : 'rules haven’t'} been posted for {formatDate(`${lastMonth}-01`)}. <button type="button" className="link" onClick={() => { setPeriod(lastMonth); setScope(''); setPreview(null); }}>Set up the run</button></li>}
              {noStats.length > 0 && <li><b>{noStats.length}</b> {noStats.length === 1 ? 'rule splits' : 'rules split'} by a statistic with no values for last month: {noStats.map((r) => r.name).join(', ')}.</li>}
            </ul>
          </div>
        );
      })()}

      <div className="card table-wrap" aria-live="polite">
        <h2>Rules</h2>
        {data.rules.length === 0 ? (
          <EmptyState compact icon="money" title="No allocation rules yet" line="Add a rule to spread a shared cost, like rent, over the cost centres that use it." />
        ) : (
          <table className={k.collapse}>
            <thead><tr><th>Step</th><th>Rule</th><th className={k.lo}>Source</th><th>Split by</th><th className={k.lo}>Targets</th><th /></tr></thead>
            <tbody>
              {data.rules.map((r) => (
                <tr key={r.id} className={r.active ? '' : 'muted'}>
                  <td>{r.step}</td>
                  <td><strong>{r.name}</strong>{!r.active && ' (off)'}<div className="muted">{r.source_mode === 'balance' ? 'Month-end balance' : 'Month activity'} · {r.credit_mode === 'offset' ? `offset to ${accountName(r.offset_account_id)}` : 'reverses the source'}</div></td>
                  <td className={k.lo}>{describe(r)}</td>
                  <td>{BASIS[r.basis]}{r.basis === 'statistic' && <div className="muted">{data.statistics.find((s) => s.id === r.statistic_id)?.name}</div>}
                    {r.basis === 'account' && <div className="muted">{accountName(r.driver_account_id)}</div>}</td>
                  <td className={k.lo}>{r.targets.map((t) => <div key={t.cost_center_id}>{ccName(t.cost_center_id)}{r.basis === 'fixed' && ` × ${Number(t.share)}`}{t.account_id && <span className="muted"> → {accountName(t.account_id)}</span>}</div>)}</td>
                  <td className="num">
                    <button type="button" className="ghost small" onClick={() => setForm(editForm(r))} aria-label={`Edit ${r.name}`}>Edit</button>
                    <button type="button" className="ghost small" disabled={busy} onClick={() => remove(r)}>Delete</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      <div className="card">
        <h2>Run allocations</h2>
        <div className="report-filters">
          <label>Month<input type="month" value={period} onChange={(e) => { setPeriod(e.target.value); setPreview(null); }} /></label>
          <label>Rules
            <select value={scope} onChange={(e) => { setScope(e.target.value); setPreview(null); }}>
              <option value="">All active rules, in step order</option>
              {data.rules.map((r) => <option key={r.id} value={r.id}>Step {r.step}: {r.name}</option>)}
            </select>
          </label>
          <button className="ghost" disabled={busy || data.rules.length === 0} onClick={doPreview}>Preview</button>
          <button className="primary" disabled={busy || !preview} onClick={doRun}>{preview?.already_run.length ? 'Re-run and post' : 'Post'}</button>
        </div>
        <p className="muted">One balanced entry per rule, dated the last day of the month{data.lock_date ? `. Books are locked through ${formatDate(data.lock_date)}` : ''}. Preview first: nothing is posted until you choose Post.</p>
        {preview && (
          <div className="stack">
            {preview.already_run.length > 0 && <p className="muted">Already posted this month: {preview.already_run.map((id) => data.rules.find((r) => r.id === id)?.name).join(', ')}. Posting again reverses those entries first.</p>}
            {preview.results.map((res) => (
              <div key={res.rule_id} className="table-wrap">
                <h3>Step {res.step}: {res.name} <span className="muted">{res.skipped ? 'nothing to allocate' : money(res.amount)}</span></h3>
                {!res.skipped && (
                  <table>
                    <thead><tr><th>Account</th><th>Cost centre</th><th className="num">Share</th><th className="num">Exact</th><th className="num">Debit</th><th className="num">Credit</th></tr></thead>
                    <tbody>
                      {res.lines.map((l, i) => (
                        <tr key={i} className={l.side === 'source' ? 'muted' : ''}>
                          <td>{accountName(l.account_id)}</td>
                          <td>{ccName(l.cost_center_id)}</td>
                          <td className="num">{l.share_pct !== undefined ? `${Number(l.share_pct).toFixed(2)}%` : 'source'}</td>
                          <td className="num">{l.exact !== undefined ? Number(l.exact).toFixed(4) : ''}</td>
                          <td className="num">{Number(l.debit) ? money(Number(l.debit)) : ''}</td>
                          <td className="num">{Number(l.credit) ? money(Number(l.credit)) : ''}</td>
                        </tr>
                      ))}
                      <tr>
                        <td colSpan={4}><strong>Total</strong></td>
                        <td className="num"><strong>{money(res.lines.reduce((s, l) => s + Number(l.debit), 0))}</strong></td>
                        <td className="num"><strong>{money(res.lines.reduce((s, l) => s + Number(l.credit), 0))}</strong></td>
                      </tr>
                    </tbody>
                  </table>
                )}
              </div>
            ))}
          </div>
        )}
      </div>

      <div className="card table-wrap">
        <h2>Statistics</h2>
        <p className="muted">Monthly figures per cost centre to split by, such as floor space or machine hours. Headcount comes from HR automatically.</p>
        {data.statistics.length === 0 ? <p className="muted">None yet.</p> : (
          <table>
            <thead><tr><th>Statistic</th><th>Latest values</th><th /></tr></thead>
            <tbody>
              {data.statistics.map((s) => {
                const latest = s.values.reduce((m, v) => (v.month > m ? v.month : m), '');
                return (
                  <tr key={s.id}>
                    <td><strong>{s.name}</strong> {s.unit && <span className="muted">{s.unit}</span>}</td>
                    <td className="muted">{latest ? `${formatDate(latest)}: ${s.values.filter((v) => v.month === latest).map((v) => `${ccName(v.cost_center_id)} ${Number(v.value)}`).join(', ')}` : 'No values'}</td>
                    <td className="num">
                      <button type="button" className="ghost small" onClick={() => openStat(s, period)}>Enter values</button>
                      <button type="button" className="ghost small" disabled={busy} onClick={() => deleteStat(s)}>Delete</button>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
        <button type="button" className="ghost small" disabled={busy} onClick={addStatistic}>Add statistic</button>
        {stat && (
          <form onSubmit={saveStat}>
            <h3>{data.statistics.find((s) => s.id === stat.id)?.name}</h3>
            <div className="form-grid">
              <label>Month<input type="month" value={stat.month} onChange={(e) => {
                const s = data.statistics.find((x) => x.id === stat.id);
                if (s) openStat(s, e.target.value);
              }} /></label>
              {data.cost_centers.map((c) => (
                <label key={c.id}>{c.name}<input type="number" min="0" step="any" value={stat.values[c.id] ?? ''}
                  onChange={(e) => setStat({ ...stat, values: { ...stat.values, [c.id]: e.target.value } })} /></label>
              ))}
            </div>
            <div className="form-actions">
              <button type="button" onClick={() => setStat(null)}>Cancel</button>
              <button className="primary" disabled={busy}>Save values</button>
            </div>
          </form>
        )}
      </div>

      <div className="card table-wrap">
        <h2>History</h2>
        {data.runs.length === 0 ? <p className="muted">No allocations posted yet.</p> : (
          <table className={k.collapse}>
            <thead><tr><th>Month</th><th>Rule</th><th className="num">Amount</th><th className={k.lo}>Entry</th><th>Status</th><th /></tr></thead>
            <tbody>
              {data.runs.map((r) => (
                <tr key={r.id} className={r.status === 'posted' ? '' : 'muted'}>
                  <td>{formatDate(r.period_start)} to {formatDate(r.period_end)}</td>
                  <td>{r.rule}</td>
                  <td className="num">{money(r.amount)}</td>
                  <td className={k.lo}>{r.entry_number ? `#${r.entry_number}` : '—'}{r.reversal_number && ` reversed by #${r.reversal_number}`}</td>
                  <td>{r.status === 'posted' ? 'Posted' : 'Reversed'}</td>
                  <td className="num">{r.status === 'posted' && <button type="button" className="ghost small" disabled={busy} onClick={() => reverse(r)}>Reverse</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
