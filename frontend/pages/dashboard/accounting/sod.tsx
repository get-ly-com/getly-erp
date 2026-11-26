import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import { PageHead, styles } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function SegregationOfDuties() {
  return <AppShell><Sod /></AppShell>;
}

type Duty = { code: string; name: string; area: string; performed_by: string };
type Member = { user_id: string; role: string; email: string | null; duties: Record<string, boolean>; overrides: string[] };
type Rule = { id: string; code: string; duty_a: string; duty_b: string; severity: string; mitigation: string | null; mode: 'report' | 'block'; is_active: boolean };
type Conflict = { user_id: string; email: string | null; role: string; rule_code: string; severity: string; mode: string; mitigation: string | null; duty_a: string; duty_b: string };
type Violation = { rule_code: string; user_id: string; email: string | null; record_type: string; record_id: string; record_label: string | null; happened_at: string | null; severity: string };
type Test = { id: string; tested_on: string; result: string; evidence: string | null; deficiency: string; tester_email: string | null };
type Control = { id: string; code: string; title: string; objective: string | null; owner_user: string | null; owner_email: string | null; frequency: string; test_steps: string | null; deficiency: string; tests: Test[] };
type Item = { id: string; user_id: string; email: string | null; role: string; duties: string[]; conflicts: number; decision: string; note: string | null; reviewer_email: string | null; signed_at: string | null };
type Review = { id: string; period: string; status: string; created_at: string; items: Item[] };
type Data = { can_manage: boolean; duties: Duty[]; members: Member[]; rules: Rule[]; conflicts: Conflict[]; violations: Violation[]; controls: Control[]; reviews: Review[] };

const TABS = [
  { key: 'matrix', label: 'Duties' },
  { key: 'conflicts', label: 'Conflicts' },
  { key: 'violations', label: 'Violations' },
  { key: 'controls', label: 'Control testing' },
  { key: 'review', label: 'Access review' }
] as const;
type Tab = typeof TABS[number]['key'];

const DEFICIENCY: Record<string, string> = { none: 'None', deficiency: 'Deficiency', significant: 'Significant deficiency', material_weakness: 'Material weakness' };

function quarter() {
  const d = new Date();
  return `${d.getFullYear()}-Q${Math.floor(d.getMonth() / 3) + 1}`;
}

function Sod() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('matrix');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('accounting', 'sod_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);

  useEffect(() => { load(); }, [load]);

  const act = (task: () => Promise<unknown>, done: string) => run(async () => {
    try {
      await task();
      toast.success(done);
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Segregation of duties didn’t load" message={error} onRetry={() => { load(); }} /> : <SkeletonTable rows={8} columns={5} />}</div>;
  }

  const dutyName = (c: string) => data.duties.find((d) => d.code === c)?.name || c;
  const who = (email: string | null, id: string) => email || id.slice(0, 8);
  const serious = data.conflicts.filter((c) => ['high', 'critical'].includes(c.severity) && c.mode !== 'block' && !c.mitigation).length;
  const weak = data.controls.filter((c) => c.deficiency === 'significant' || c.deficiency === 'material_weakness').length;
  const untested = data.controls.filter((c) => c.tests.length === 0).length;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Segregation of duties" line="Who may do what in finance, which combinations are risky, where the same person did both sides of a transaction, and the controls that cover it." />
      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {(data.violations.length > 0 || serious > 0 || weak > 0 || untested > 0) && (
        <div className={`card ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {data.violations.length > 0 && <li>{data.violations.length} {data.violations.length === 1 ? 'record shows' : 'records show'} the same person doing both sides. <button type="button" className="small" onClick={() => setTab('violations')}>Review violations</button></li>}
            {serious > 0 && <li>{serious} high or critical {serious === 1 ? 'conflict has' : 'conflicts have'} no mitigating control and isn’t blocked. <button type="button" className="small" onClick={() => setTab('conflicts')}>See conflicts</button></li>}
            {weak > 0 && <li>{weak} {weak === 1 ? 'control has' : 'controls have'} a significant deficiency or material weakness.</li>}
            {untested > 0 && <li>{untested} {untested === 1 ? 'control has' : 'controls have'} never been tested. <button type="button" className="small" onClick={() => setTab('controls')}>Open control testing</button></li>}
          </ul>
        </div>
      )}

      <div className="tabs" role="tablist" aria-label="Segregation of duties">
        {TABS.map((t) => (
          <button key={t.key} type="button" role="tab" aria-selected={tab === t.key} className={tab === t.key ? 'active' : ''} onClick={() => setTab(t.key)}>
            {t.label}
            {t.key === 'conflicts' && data.conflicts.length > 0 && ` (${data.conflicts.length})`}
            {t.key === 'violations' && data.violations.length > 0 && ` (${data.violations.length})`}
          </button>
        ))}
      </div>

      {tab === 'matrix' && (
        <div className="card table-wrap" aria-live="polite">
          <h2>Duties matrix</h2>
          <p className="muted">Ticks start from each person&apos;s role (owners and admins can do everything; accountants everything except approvals, lock dates and write-offs; viewers nothing). A change you make here is marked with *. Untick and tick again to set a duty explicitly; use Reset to go back to the role default.</p>
          <table>
            <thead>
              <tr><th>Duty</th>{data.members.map((m) => <th key={m.user_id}>{who(m.email, m.user_id)}<br /><span className="muted">{m.role}</span></th>)}</tr>
            </thead>
            <tbody>
              {data.duties.map((d) => (
                <tr key={d.code}>
                  <td>{d.name}<br /><span className="muted">{d.area} · {d.performed_by}</span></td>
                  {data.members.map((m) => {
                    const on = !!m.duties[d.code];
                    const over = m.overrides.includes(d.code);
                    return (
                      <td key={m.user_id}>
                        <input type="checkbox" aria-label={`${who(m.email, m.user_id)}: ${d.name}`} checked={on} disabled={!data.can_manage || busy}
                          onChange={() => act(() => rpc('accounting', 'sod_set_duty', { p_user: m.user_id, p_duty: d.code, p_allowed: !on }), 'Duty updated')} />
                        {over && <> * <button type="button" className="ghost small" aria-label={`Reset ${d.name} for ${who(m.email, m.user_id)} to role default`} disabled={!data.can_manage || busy}
                          onClick={() => act(() => rpc('accounting', 'sod_set_duty', { p_user: m.user_id, p_duty: d.code, p_allowed: null }), 'Back to role default')}>Reset</button></>}
                      </td>
                    );
                  })}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {tab === 'conflicts' && (
        <>
          <div className="card table-wrap">
            <h2>Conflict rules</h2>
            <p className="muted">&quot;Report&quot; only lists problems. &quot;Block&quot; stops the second action when the same person already did the first one on that record.</p>
            <table>
              <thead><tr><th>Rule</th><th>Severity</th><th>Mitigating control</th><th>Mode</th><th>Active</th></tr></thead>
              <tbody>{data.rules.map((r) => <RuleRow key={r.id} rule={r} dutyName={dutyName} disabled={!data.can_manage || busy}
                onSave={(p) => act(() => rpc('accounting', 'sod_save_rule', { p_rule: r.id, ...p }), 'Rule saved')} />)}</tbody>
            </table>
          </div>
          <div className="card table-wrap">
            <h2>People with conflicting duties</h2>
            {data.conflicts.length === 0 ? <EmptyState compact tone="done" icon="check" title="No conflicts" line="Nobody holds both sides of an active rule." /> : (
              <table>
                <thead><tr><th>Person</th><th>Role</th><th>Holds both</th><th>Severity</th><th>Mitigation</th></tr></thead>
                <tbody>{data.conflicts.map((c) => (
                  <tr key={c.user_id + c.rule_code}>
                    <td>{who(c.email, c.user_id)}</td><td>{c.role}</td>
                    <td>{dutyName(c.duty_a)} + {dutyName(c.duty_b)}</td>
                    <td>{c.severity}{c.mode === 'block' ? ' (blocked)' : ''}</td>
                    <td className="muted">{c.mitigation}</td>
                  </tr>
                ))}</tbody>
              </table>
            )}
          </div>
        </>
      )}

      {tab === 'violations' && (
        <div className="card table-wrap">
          <h2>Actual violations</h2>
          <p className="muted">Records where history shows the same person did both sides (from the audit log, bill approvals, payment runs and vendor bank changes).</p>
          {data.violations.length === 0 ? <EmptyState compact tone="done" icon="check" title="No violations found" line="Nobody did both sides of a transaction." /> : (
            <table className={styles.collapse}>
              <thead><tr><th className={styles.lo}>When</th><th>Rule</th><th>Person</th><th>Record</th><th>Severity</th></tr></thead>
              <tbody>{data.violations.map((v, i) => {
                const rule = data.rules.find((r) => r.code === v.rule_code);
                return (
                  <tr key={i}>
                    <td className={styles.lo}>{v.happened_at ? formatDate(v.happened_at) : '-'}</td>
                    <td>{rule ? `${dutyName(rule.duty_a)} + ${dutyName(rule.duty_b)}` : v.rule_code}</td>
                    <td>{who(v.email, v.user_id)}</td>
                    <td>{v.record_type.replace('_', ' ')} {v.record_label}</td>
                    <td>{v.severity}</td>
                  </tr>
                );
              })}</tbody>
            </table>
          )}
        </div>
      )}

      {tab === 'controls' && (
        <Controls data={data} busy={busy} act={act} />
      )}

      {tab === 'review' && (
        <AccessReview data={data} busy={busy} act={act} dutyName={dutyName} />
      )}
    </div>
  );
}

function RuleRow({ rule, dutyName, disabled, onSave }: { rule: Rule; dutyName: (c: string) => string; disabled: boolean;
  onSave: (p: Record<string, unknown>) => void }) {
  const [mitigation, setMitigation] = useState(rule.mitigation || '');
  const save = (p: Partial<{ p_severity: string; p_mode: string; p_active: boolean }>) => onSave({
    p_severity: rule.severity, p_mode: rule.mode, p_mitigation: mitigation, p_active: rule.is_active, ...p
  });
  return (
    <tr>
      <td>{dutyName(rule.duty_a)}<br />vs {dutyName(rule.duty_b)}</td>
      <td>
        <select aria-label="Severity" value={rule.severity} disabled={disabled} onChange={(e) => save({ p_severity: e.target.value })}>
          {['low', 'medium', 'high', 'critical'].map((s) => <option key={s} value={s}>{s}</option>)}
        </select>
      </td>
      <td>
        <textarea aria-label="Mitigating control" rows={2} value={mitigation} disabled={disabled} onChange={(e) => setMitigation(e.target.value)} />
        {mitigation !== (rule.mitigation || '') && <button type="button" className="small" disabled={disabled} onClick={() => save({})}>Save</button>}
      </td>
      <td>
        <select aria-label="Mode" value={rule.mode} disabled={disabled} onChange={(e) => save({ p_mode: e.target.value })}>
          <option value="report">Report only</option>
          <option value="block">Block</option>
        </select>
      </td>
      <td><input type="checkbox" aria-label="Rule active" checked={rule.is_active} disabled={disabled} onChange={() => save({ p_active: !rule.is_active })} /></td>
    </tr>
  );
}

type ActFn = (task: () => Promise<unknown>, done: string) => void;

function Controls({ data, busy, act }: { data: Data; busy: boolean; act: ActFn }) {
  const [open, setOpen] = useState<string | null>(null);
  const [test, setTest] = useState({ date: today(), result: 'pass', evidence: '', deficiency: 'none' });
  const [draft, setDraft] = useState({ title: '', frequency: 'quarterly', steps: '' });
  const disabled = !data.can_manage || busy;

  return (
    <div className="card table-wrap">
      <h2>Control register</h2>
      <p className="muted">SOX-style controls: owner, how often, how to test, and the result of each test with evidence.</p>
      <table>
        <thead><tr><th>Control</th><th>Owner</th><th>Frequency</th><th>Last test</th><th>Deficiency</th><th /></tr></thead>
        <tbody>
          {data.controls.map((c) => {
            const last = c.tests[0];
            return [
              <tr key={c.id}>
                <td><strong>{c.code}</strong> {c.title}<br /><span className="muted">{c.objective}</span></td>
                <td>
                  <select aria-label={`Owner of ${c.code}`} value={c.owner_user || ''} disabled={disabled}
                    onChange={(e) => act(() => rpc('accounting', 'sod_save_control', { p_id: c.id, p_code: c.code, p_title: c.title, p_objective: c.objective,
                      p_owner: e.target.value || null, p_frequency: c.frequency, p_test_steps: c.test_steps, p_deficiency: c.deficiency }), 'Owner set')}>
                    <option value="">No owner</option>
                    {data.members.map((m) => <option key={m.user_id} value={m.user_id}>{m.email || m.user_id.slice(0, 8)}</option>)}
                  </select>
                </td>
                <td>{c.frequency.replace('_', ' ')}</td>
                <td>{last ? `${formatDate(last.tested_on)}: ${last.result.replace('_', ' ')}` : 'Not tested'}</td>
                <td>{DEFICIENCY[c.deficiency]}</td>
                <td><button type="button" className="ghost small" onClick={() => setOpen(open === c.id ? null : c.id)}>{open === c.id ? 'Close' : 'Test'}</button></td>
              </tr>,
              open === c.id && (
                <tr key={c.id + '-t'}>
                  <td colSpan={6}>
                    <p><strong>Test steps:</strong> {c.test_steps || 'None written yet.'}</p>
                    <div className="actions">
                      <label>Tested on <input type="date" value={test.date} onChange={(e) => setTest({ ...test, date: e.target.value })} /></label>
                      <label>Result <select value={test.result} onChange={(e) => setTest({ ...test, result: e.target.value })}>
                        <option value="pass">Pass</option><option value="fail">Fail</option><option value="not_applicable">Not applicable</option>
                      </select></label>
                      <label>Deficiency <select value={test.deficiency} onChange={(e) => setTest({ ...test, deficiency: e.target.value })}>
                        {Object.entries(DEFICIENCY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                      </select></label>
                    </div>
                    <textarea aria-label="Evidence" rows={2} placeholder="Evidence: what you looked at and what you found" value={test.evidence}
                      onChange={(e) => setTest({ ...test, evidence: e.target.value })} />
                    <button type="button" disabled={disabled} onClick={() => act(() => rpc('accounting', 'sod_record_test', {
                      p_control: c.id, p_tested_on: test.date, p_result: test.result, p_evidence: test.evidence, p_deficiency: test.deficiency
                    }), 'Test recorded')}>Record test</button>
                    {c.tests.length > 0 && (
                      <table>
                        <thead><tr><th>Date</th><th>Result</th><th>Tester</th><th>Evidence</th><th>Deficiency</th></tr></thead>
                        <tbody>{c.tests.map((t) => (
                          <tr key={t.id}><td>{formatDate(t.tested_on)}</td><td>{t.result.replace('_', ' ')}</td><td>{t.tester_email}</td>
                            <td className="muted">{t.evidence}</td><td>{DEFICIENCY[t.deficiency]}</td></tr>
                        ))}</tbody>
                      </table>
                    )}
                  </td>
                </tr>
              )
            ];
          })}
        </tbody>
      </table>
      {data.can_manage && (
        <div className="stack">
          <h3>Add a control</h3>
          <div className="actions">
            <input aria-label="Control title" placeholder="Control title" value={draft.title} onChange={(e) => setDraft({ ...draft, title: e.target.value })} />
            <select aria-label="Frequency" value={draft.frequency} onChange={(e) => setDraft({ ...draft, frequency: e.target.value })}>
              {['daily', 'weekly', 'monthly', 'quarterly', 'annually', 'per_event'].map((f) => <option key={f} value={f}>{f.replace('_', ' ')}</option>)}
            </select>
          </div>
          <textarea aria-label="Test steps" rows={2} placeholder="Test steps" value={draft.steps} onChange={(e) => setDraft({ ...draft, steps: e.target.value })} />
          <button type="button" disabled={busy || !draft.title.trim()} onClick={() => act(async () => {
            await rpc('accounting', 'sod_save_control', { p_id: null, p_code: null, p_title: draft.title, p_objective: null,
              p_owner: null, p_frequency: draft.frequency, p_test_steps: draft.steps, p_deficiency: 'none' });
            setDraft({ title: '', frequency: 'quarterly', steps: '' });
          }, 'Control added')}>Add control</button>
        </div>
      )}
    </div>
  );
}

function AccessReview({ data, busy, act, dutyName }: { data: Data; busy: boolean; act: ActFn; dutyName: (c: string) => string }) {
  const [period, setPeriod] = useState(quarter());
  const [notes, setNotes] = useState<Record<string, string>>({});
  const disabled = !data.can_manage || busy;

  return (
    <div className="stack">
      {data.can_manage && (
        <div className="card actions">
          <label>Period <input value={period} onChange={(e) => setPeriod(e.target.value)} /></label>
          <button type="button" disabled={disabled} onClick={() => act(() => rpc('accounting', 'sod_start_review', { p_period: period }), 'Access review started')}>
            Start access review
          </button>
          <span className="muted">Takes a snapshot of every member and their duties for sign-off.</span>
        </div>
      )}
      {data.reviews.length === 0 && <p className="muted">No access reviews yet.</p>}
      {data.reviews.map((rv) => (
        <div className="card table-wrap" key={rv.id}>
          <h2>{rv.period} <span className="muted">({rv.status === 'completed' ? 'completed' : `${rv.items.filter((i) => i.decision === 'pending').length} left to sign`})</span></h2>
          <table>
            <thead><tr><th>Person</th><th>Role</th><th>Duties</th><th>Conflicts</th><th>Decision</th><th>Signed</th></tr></thead>
            <tbody>{rv.items.map((i) => (
              <tr key={i.id}>
                <td>{i.email || i.user_id.slice(0, 8)}</td>
                <td>{i.role}</td>
                <td className="muted">{i.duties.map(dutyName).join(', ') || 'None'}</td>
                <td>{i.conflicts}</td>
                <td>
                  {i.decision !== 'pending' ? <>{i.decision}{i.note ? `: ${i.note}` : ''}</> : rv.status === 'open' && (
                    <>
                      <input aria-label={`Note for ${i.email || i.user_id.slice(0, 8)}`} placeholder="Note" value={notes[i.id] || ''} onChange={(e) => setNotes({ ...notes, [i.id]: e.target.value })} />
                      {(['keep', 'change', 'revoke'] as const).map((d) => (
                        <button key={d} type="button" className={d === 'revoke' ? 'small danger' : 'small'} disabled={disabled}
                          onClick={async () => (d !== 'revoke' || (await confirmDialog(`Mark access for ${i.email || 'this person'} to be revoked?`))) && act(() => rpc('accounting', 'sod_sign_review_item', { p_item: i.id, p_decision: d, p_note: notes[i.id] || null }), 'Signed off')}>
                          {d === 'keep' ? 'Keep' : d === 'change' ? 'Needs change' : 'Revoke'}
                        </button>
                      ))}
                    </>
                  )}
                </td>
                <td>{i.signed_at ? `${i.reviewer_email || ''} ${formatDate(i.signed_at)}` : '-'}</td>
              </tr>
            ))}</tbody>
          </table>
        </div>
      ))}
    </div>
  );
}
