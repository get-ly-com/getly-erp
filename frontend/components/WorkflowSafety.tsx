// Workflow version history and test runs (migration 1637). Rules only, no AI.
// The test run uses the workflow engine's own condition test in the database and performs no action.
import { useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { dateTime } from '@/components/IntegrationsNav';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

type Cond = { field: string; op: string; value: string };
export type Version = {
  version: number; name: string; event_type: string; conditions: Cond[]; actions: any[]; is_active: boolean; note: string | null;
  restored_from: number | null; at: string; by: string | null; tested_at: string | null; tested_events: number | null; tested_by: string | null;
};
type Step = { field: string; op: string; value: string; actual: string | null; pass: boolean; checked: boolean };
type ActionResult = { type: 'notify'; people: number; emails: string[]; title: string; body: string } | { type: 'webhook'; url: string; signed: boolean } | { type: 'pushover'; title: string; body: string; when: string; blocked: string | null };
type TestResult = {
  workflow: string; event_type: string; is_active: boolean; checked: number; would_run: number;
  results: { event_id: string; at: string; label: string; conditions: Step[]; would_run: boolean; actions: ActionResult[] }[];
  recent: { id: string; at: string; label: string }[];
};
export type Labels = { event: (type: string) => string; op: Record<string, string> };

const ZERO = '00000000-0000-0000-0000-000000000000';
const GOOD = { color: 'var(--good)' };
const BAD = { color: 'var(--danger)' };
const NOTE = { margin: 0, padding: '8px 12px', borderRadius: 8, color: 'var(--good)', background: 'var(--good-soft)' };
const WARN = { margin: 0, padding: '8px 12px', borderRadius: 8, color: 'var(--warn)', background: 'var(--warn-soft)' };
const nice = (k: string) => (k || '').replace(/_/g, ' ');

// True when migration 1637 is applied and this person can use it. Anything else hides the feature.
export async function workflowSafetyAvailable(): Promise<boolean> {
  try { await rpc('core', 'workflow_versions', { p_id: ZERO }); return true; } catch { return false; }
}

// The latest version has had no test run since it was last changed. Null when it can't be told.
export async function untestedSinceChange(workflowId: string): Promise<boolean | null> {
  try {
    const list = await rpc<Version[]>('core', 'workflow_versions', { p_id: workflowId });
    return Array.isArray(list) && list.length > 0 ? !list[0].tested_at : null;
  } catch { return null; }
}

const condLine = (c: Cond, labels: Labels) => `${nice(c.field)} ${labels.op[c.op] || c.op}${['is_set', 'is_empty'].includes(c.op) ? '' : ` ${c.value ?? ''}`}`;
const actionLine = (a: any) => {
  if (a?.type === 'webhook') return `Send to ${a.url}`;
  if (a?.type === 'pushover') return `Pushover: “${a.title || ''}”${a.body ? ` / ${a.body}` : ''}${a.when && a.when !== 'always' ? (a.when === 'work_hours' ? ' (working hours only)' : ' (outside working hours only)') : ''}`;
  const who = [...(a?.roles || []).map((r: string) => `every ${r}`), ...((a?.users || []).length ? [`${a.users.length} chosen ${a.users.length === 1 ? 'person' : 'people'}`] : [])].join(', ');
  return `Notify ${who || 'nobody'}: “${a?.title || ''}”${a?.body ? ` / ${a.body}` : ''}`;
};

function ListDiff({ title, before, after }: { title: string; before: string[]; after: string[] }) {
  const removed = before.filter((x) => !after.includes(x));
  const added = after.filter((x) => !before.includes(x));
  if (!removed.length && !added.length) return null;
  return (
    <div>
      <strong className="small">{title}</strong>
      <ul className="small" style={{ margin: '4px 0 0', paddingLeft: 18 }}>
        {removed.map((x, i) => <li key={`r${i}`} style={BAD}>Removed: {x}</li>)}
        {added.map((x, i) => <li key={`a${i}`} style={GOOD}>Added: {x}</li>)}
      </ul>
    </div>
  );
}

function VersionDiff({ older, newer, labels }: { older: Version | undefined; newer: Version; labels: Labels }) {
  if (!older) return <p className="muted small" style={{ margin: 0 }}>First version: {labels.event(newer.event_type)}, {newer.conditions.length} condition(s), {newer.actions.length} action(s).</p>;
  const nameChanged = (older.name || '') !== (newer.name || '');
  const triggerChanged = older.event_type !== newer.event_type;
  const conds = [older.conditions.map((c) => condLine(c, labels)), newer.conditions.map((c) => condLine(c, labels))];
  const acts = [older.actions.map(actionLine), newer.actions.map(actionLine)];
  const same = !nameChanged && !triggerChanged && JSON.stringify(conds[0]) === JSON.stringify(conds[1]) && JSON.stringify(acts[0]) === JSON.stringify(acts[1]);
  return (
    <div className="stack" style={{ gap: 6 }}>
      <span className="muted small">Changes from version {older.version}</span>
      {same && <p className="muted small" style={{ margin: 0 }}>No visible change (only details such as chosen people’s order).</p>}
      {nameChanged && <p className="small" style={{ margin: 0 }}><strong>Name:</strong> <span style={BAD}>{older.name || '—'}</span> → <span style={GOOD}>{newer.name || '—'}</span></p>}
      {triggerChanged && <p className="small" style={{ margin: 0 }}><strong>When:</strong> <span style={BAD}>{labels.event(older.event_type)}</span> → <span style={GOOD}>{labels.event(newer.event_type)}</span></p>}
      <ListDiff title="Only if" before={conds[0]} after={conds[1]} />
      <ListDiff title="Then" before={acts[0]} after={acts[1]} />
    </div>
  );
}

export function WorkflowVersions({ workflowId, name, labels, onClose, onRestored }: { workflowId: string; name: string; labels: Labels; onClose: () => void; onRestored: () => void }) {
  const [list, setList] = useState<Version[] | null>(null);
  const [open, setOpen] = useState<number | null>(null);
  const { busy, run } = useSubmit();

  const load = () => rpc<Version[]>('core', 'workflow_versions', { p_id: workflowId }).then((data) => {
    setList(data || []);
    setOpen((current) => current ?? data?.[0]?.version ?? null);
  }).catch((err: any) => { toast.error('Could not open the history', { detail: err.message }); onClose(); });
  useEffect(() => { load(); }, [workflowId]);

  const restore = (v: Version) => run(async () => {
    if (!(await confirmDialog(`Roll “${name}” back to version ${v.version}?`, { detail: 'Its trigger, conditions and actions go back to that version. On/off stays as it is. The current version is kept in the history.', confirmLabel: `Roll back to version ${v.version}` }))) return;
    try {
      const res = await rpc<{ version: number }>('core', 'workflow_version_restore', { p_id: workflowId, p_version: v.version });
      toast.success(`Rolled back. This is now version ${res.version}.`, { detail: 'Use Test run to check it before relying on it.' });
      setOpen(null);
      await load();
      onRestored();
    } catch (err: any) { toast.error('Could not roll back', { detail: err.message }); }
  });

  return (
    <Modal title={`History: ${name}`} onClose={onClose}>
      <div className="stack">
        <p className="muted small" style={{ margin: 0 }}>Every change to the trigger, conditions or actions is kept. Turning a workflow on or off is not a new version.</p>
        {!list ? <p className="muted">Loading…</p> : list.length === 0 ? <p className="muted">No versions yet. The next save starts the history.</p> : (
          <ul style={{ listStyle: 'none', padding: 0, margin: 0 }} className="stack">
            {list.map((v, i) => (
              <li key={v.version} className="card stack" style={{ padding: 12, gap: 8 }}>
                <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
                  <button type="button" className="ghost small" aria-expanded={open === v.version} onClick={() => setOpen(open === v.version ? null : v.version)}>
                    <strong>Version {v.version}</strong>{i === 0 && ' (current)'}
                  </button>
                  <span className="small muted">{dateTime(v.at)} · {v.by || 'unknown'}{v.note ? ` · ${v.note}` : ''}</span>
                </div>
                {v.tested_at && <span className="small" style={GOOD}>Test run {dateTime(v.tested_at)} on {v.tested_events} event{v.tested_events === 1 ? '' : 's'}{v.tested_by ? ` by ${v.tested_by}` : ''}</span>}
                {open === v.version && (
                  <>
                    <VersionDiff older={list[i + 1]} newer={v} labels={labels} />
                    {i > 0 && <div><button type="button" className="ghost small" disabled={busy} onClick={() => restore(v)}>Roll back to this version</button></div>}
                  </>
                )}
              </li>
            ))}
          </ul>
        )}
        <div className="row-actions"><button type="button" className="ghost" onClick={onClose}>Close</button></div>
      </div>
    </Modal>
  );
}

export function WorkflowTestRun({ workflowId, name, labels, onClose, onTested }: { workflowId: string; name: string; labels: Labels; onClose: () => void; onTested?: () => void }) {
  const [pick, setPick] = useState('');
  const [result, setResult] = useState<TestResult | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const test = (eventId: string) => run(async () => {
    try {
      setError('');
      setResult(await rpc<TestResult>('core', 'workflow_test_run', { p_id: workflowId, p_event: eventId || null, p_limit: 5 }));
      onTested?.();
    } catch (err: any) { setError(err.message); }
  });
  useEffect(() => { test(''); }, [workflowId]);

  return (
    <Modal title={`Test run: ${name}`} onClose={onClose}>
      <div className="stack">
        <p className="small" style={NOTE} role="status"><strong>Test run only. Nothing was sent or changed:</strong> no notifications, no webhooks, no records touched. It shows what the workflow would do with real past events.</p>
        <label className="small">Test against
          <select value={pick} disabled={busy} onChange={(e) => { setPick(e.target.value); test(e.target.value); }}>
            <option value="">The last 5 events</option>
            {(result?.recent || []).map((r) => <option key={r.id} value={r.id}>{r.label} · {dateTime(r.at)}</option>)}
          </select>
        </label>
        {error && <p className="error small" style={{ margin: 0 }}>{error}</p>}
        {busy && !result && <p className="muted">Checking…</p>}
        {result && (
          <>
            {!result.is_active && <p className="small" style={WARN}>This workflow is off, so for now it would not run at all. The results show what it would do once turned on.</p>}
            {result.checked === 0 ? (
              <p className="muted">No “{labels.event(result.event_type)}” events in this company yet, so there is nothing to test against.</p>
            ) : (
              <p className="small" style={{ margin: 0 }}><strong>{result.would_run} of {result.checked}</strong> event{result.checked === 1 ? '' : 's'} would have run this workflow.</p>
            )}
            {result.results.map((r) => (
              <div key={r.event_id} className="card stack" style={{ padding: 12, gap: 6 }}>
                <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
                  <strong className="small">{r.label}</strong>
                  <span className="small muted">{dateTime(r.at)}</span>
                </div>
                {r.conditions.length === 0 ? <span className="small muted">No conditions: runs every time.</span> : (
                  <ol className="small" style={{ margin: 0, paddingLeft: 18 }}>
                    {r.conditions.map((c, i) => (
                      <li key={i}>
                        {condLine(c, labels)}: {' '}
                        {!c.checked ? <span className="muted">not checked (an earlier condition failed)</span>
                          : c.pass ? <span style={GOOD}>passes</span> : <span style={BAD}>fails</span>}
                        <span className="muted"> (value: {c.actual === null || c.actual === '' ? 'empty' : c.actual})</span>
                      </li>
                    ))}
                  </ol>
                )}
                <strong className="small" style={r.would_run ? GOOD : BAD}>{r.would_run ? 'Would run these actions:' : 'Would not run. These actions would be skipped:'}</strong>
                <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
                  {r.actions.map((a, i) => (
                    <li key={i} className={r.would_run ? undefined : 'muted'}>
                      {a.type === 'notify'
                        ? <>Notify {a.people} {a.people === 1 ? 'person' : 'people'}{a.emails.length ? ` (${a.emails.join(', ')})` : ''}: “{a.title}”{a.body ? ` / ${a.body}` : ''}</>
                        : a.type === 'pushover' ? <>{actionLine(a)}{a.blocked ? ` Not sent for now: ${a.blocked}` : ''}</>
                        : <>Send to {a.url}{a.signed ? ' (signed)' : ''}</>}
                    </li>
                  ))}
                </ul>
              </div>
            ))}
          </>
        )}
        <div className="row-actions"><button type="button" className="ghost" onClick={onClose}>Close</button></div>
      </div>
    </Modal>
  );
}
