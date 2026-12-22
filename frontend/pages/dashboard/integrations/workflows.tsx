import { FormEvent, useCallback, useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import IntegrationsNav, { IntegrationsLoading, dateTime } from '@/components/IntegrationsNav';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';
import DescribeWorkflow, { describeAvailable } from '@/components/DescribeWorkflow';
import { LOUDNESS, SEND_WHEN } from '@/lib/pushoverChoices';
import { WORKFLOW_TEMPLATES } from '@/lib/workflowTemplates';
import { Labels, WorkflowTestRun, WorkflowVersions, untestedSinceChange, workflowSafetyAvailable } from '@/components/WorkflowSafety';

// Workflows: "when this happens, and these hold, do this". Runs in the database on every event; rules only.

type Cond = { field: string; op: string; value: string };
type Action = { type: 'notify'; roles: string[]; users: string[]; title: string; body: string; link: string } | { type: 'webhook'; url: string } | { type: 'pushover'; title: string; body: string; priority: number; when: string };
type Workflow = { id: string; name: string; event_type: string; conditions: Cond[]; actions: Action[]; is_active: boolean; runs: number; last_run_at: string | null; has_secret: boolean; failed: number };
type Overview = { workflows: Workflow[]; runs: { workflow: string; outcome: string; detail: any; at: string }[]; events: Record<string, string[]>; people: { id: string; role: string; email: string }[] };
type Draft = { id: string | null; name: string; event_type: string; conditions: Cond[]; actions: Action[]; is_active: boolean; webhook_secret: string; has_secret: boolean };

const EVENT_LABEL: Record<string, string> = {
  'invoice.created': 'An invoice is created', 'invoice.sent': 'An invoice is sent', 'invoice.void': 'An invoice is voided',
  'payment.received': 'A customer payment comes in', 'payment.made': 'A supplier is paid', 'payment.voided': 'A payment is voided',
  'bill.created': 'A bill is entered', 'bill.open': 'A bill is approved', 'bill.void': 'A bill is voided',
  'po.draft': 'A purchase order is drafted', 'po.pending': 'A purchase order waits for approval', 'po.approved': 'A purchase order is approved',
  'po.rejected': 'A purchase order is rejected', 'po.billed': 'A purchase order is billed',
  'quote.draft': 'A quote is drafted', 'quote.sent': 'A quote is sent', 'quote.accepted': 'A quote is accepted', 'quote.declined': 'A quote is declined',
  'request.draft': 'A purchase request is drafted', 'request.pending': 'A purchase request waits for approval', 'request.approved': 'A purchase request is approved',
  'request.rejected': 'A purchase request is rejected', 'request.cancelled': 'A purchase request is cancelled',
  'job.completed': 'A field job is completed', 'job.invoiced': 'A field job is invoiced', 'stock.low': 'Stock runs low',
  'ticket.created': 'A support ticket arrives', 'lead.created': 'A lead arrives', 'deal.created': 'A deal is added',
  'task.created': 'A project task is added', 'project.created': 'A project is added'
};
// Fields of the record itself, offered as conditions even before the first of these events has happened
const RECORD_FIELDS: Record<string, string[]> = {
  'ticket.created': ['subject', 'priority', 'type', 'channel', 'tier', 'customer_name', 'customer_email', 'number'],
  'lead.created': ['name', 'company_name', 'source', 'country', 'industry', 'score', 'email'],
  'deal.created': ['title', 'value', 'source'],
  'task.created': ['title', 'priority', 'due_date'],
  'project.created': ['name', 'number', 'status', 'budget_amount']
};
const recordFields = (type: string) => (RECORD_FIELDS[type] || []).map((f) => `record.${f}`);
const newAction = (type: string): Action => (type === 'webhook' ? { type: 'webhook', url: '' }
  : type === 'pushover' ? { type: 'pushover', title: '', body: '', priority: 0, when: 'always' }
  : { type: 'notify', roles: ['owner'], users: [], title: '', body: '', link: '' });
const OPS: [string, string][] = [['equals', 'is'], ['not_equals', 'is not'], ['contains', 'contains'], ['greater_than', 'is more than'], ['less_than', 'is less than'], ['is_set', 'is filled in'], ['is_empty', 'is empty']];
const ROLES = ['owner', 'admin', 'accountant', 'member', 'viewer'];
const NEW: Draft = { id: null, name: '', event_type: 'invoice.created', conditions: [], actions: [{ type: 'notify', roles: ['owner'], users: [], title: '', body: '', link: '' }], is_active: true, webhook_secret: '', has_secret: false };
const nice = (k: string) => k.replace(/^record\./, '').replace(/_/g, ' ');
const LABELS: Labels = { event: (t) => EVENT_LABEL[t] || t, op: Object.fromEntries(OPS) };

export default function WorkflowsPage() {
  return <AppShell><Workflows /></AppShell>;
}

function Workflows() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState<Draft | null>(null);
  const { busy, run } = useSubmit();
  // Version history and test runs (migration 1637); hidden until that is applied.
  const [safety, setSafety] = useState(false);
  const [panel, setPanel] = useState<{ kind: 'history' | 'test'; w: Workflow } | null>(null);
  useEffect(() => { workflowSafetyAvailable().then(setSafety); }, []);
  // "Describe it" (migration 1652); hidden until that is applied.
  const [describe, setDescribe] = useState(false);
  const [describeKey, setDescribeKey] = useState(0);
  useEffect(() => { describeAvailable().then(setDescribe); }, []);

  // Pushover action (migration 8930); hidden until that is applied.
  const [pushover, setPushover] = useState(false);
  useEffect(() => { rpc('core', 'pushover_get').then(() => setPushover(true)).catch(() => setPushover(false)); }, []);

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('core', 'workflows_overview')); setError(''); } catch (e: any) { setError(e.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!draft) return;
    return run(async () => {
      try {
        const { id, has_secret, ...rest } = draft;
        await rpc('core', 'workflow_save', { p_id: id, p_data: { ...rest, name: rest.name || EVENT_LABEL[rest.event_type] || rest.event_type } });
        toast.success('Workflow saved');
        setDraft(null);
        await load();
      } catch (e: any) { setError(e.message); }
    });
  };
  const toggle = (w: Workflow) => run(async () => {
    if (!w.is_active && safety && (await untestedSinceChange(w.id))
      && !(await confirmDialog(`Turn on “${w.name}” without a test run?`, { detail: 'It has not had a test run since it was last changed. A test run shows what it would do with recent real events, without sending anything.', confirmLabel: 'Turn on anyway' }))) return;
    try { await rpc('core', 'workflow_save', { p_id: w.id, p_data: { ...w, is_active: !w.is_active } }); await load(); } catch (e: any) { setError(e.message); }
  });
  const remove = (w: Workflow) => run(async () => {
    if (!(await confirmDialog(`Delete the workflow “${w.name}”?`))) return;
    try { await rpc('core', 'workflow_delete', { p_id: w.id }); toast.success('Workflow deleted'); await load(); } catch (e: any) { setError(e.message); }
  });

  if (!data) return <div className="stack"><IntegrationsNav />{error ? <ErrorNotice message={error} onRetry={load} /> : <IntegrationsLoading />}</div>;

  const events = Array.from(new Set([...Object.keys(EVENT_LABEL), ...Object.keys(data.events)])).sort((a, b) => (EVENT_LABEL[a] || a).localeCompare(EVENT_LABEL[b] || b));
  const fields = draft ? Array.from(new Set([...(RECORD_FIELDS[draft.event_type] ? recordFields(draft.event_type) : ['amount']), ...(data.events[draft.event_type] || [])])) : [];
  const setCond = (i: number, c: Partial<Cond>) => draft && setDraft({ ...draft, conditions: draft.conditions.map((x, n) => (n === i ? { ...x, ...c } : x)) });
  const setAct = (i: number, a: any) => draft && setDraft({ ...draft, actions: draft.actions.map((x, n) => (n === i ? { ...x, ...a } : x)) as Action[] });

  return (
    <div className="stack">
      <IntegrationsNav />
      <div className="page-head">
        <div><h1>Workflows</h1><p className="muted">When something happens in ErpJoy, tell the right people or send it to another app. Runs the moment it happens.</p></div>
        {!draft && <button type="button" className="primary" onClick={() => setDraft({ ...NEW, is_active: !safety })}>New workflow</button>}
      </div>
      <ErrorNotice message={error} />

      {describe && safety && !draft && <DescribeWorkflow key={describeKey} onSaved={load} onTest={(id, name) => setPanel({ kind: 'test', w: { id, name } as Workflow })} />}

      {draft && (
        <form className="card stack" onSubmit={save}>
          <label>Name<input value={draft.name} maxLength={120} placeholder={EVENT_LABEL[draft.event_type]} onChange={(e) => setDraft({ ...draft, name: e.target.value })} /></label>
          <label><strong>When</strong>
            <select value={draft.event_type} onChange={(e) => setDraft({ ...draft, event_type: e.target.value, conditions: [] })}>
              {events.map((e) => <option key={e} value={e}>{EVENT_LABEL[e] || e}</option>)}
            </select>
          </label>

          <div className="stack">
            <strong>Only if</strong>
            {draft.conditions.length === 0 && <p className="muted small" style={{ margin: 0 }}>Every time. Add a condition to narrow it down.</p>}
            {draft.conditions.map((c, i) => (
              <div key={i} style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
                <select aria-label="Field" value={c.field} onChange={(e) => setCond(i, { field: e.target.value })}>
                  <option value="">Choose…</option>
                  {fields.map((f) => <option key={f} value={f}>{nice(f)}</option>)}
                </select>
                <select aria-label="Test" value={c.op} onChange={(e) => setCond(i, { op: e.target.value })}>{OPS.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select>
                {!['is_set', 'is_empty'].includes(c.op) && <input aria-label="Value" value={c.value} onChange={(e) => setCond(i, { value: e.target.value })} style={{ maxWidth: 200 }} />}
                <button type="button" className="ghost small" onClick={() => setDraft({ ...draft, conditions: draft.conditions.filter((_, n) => n !== i) })}>Remove</button>
              </div>
            ))}
            {draft.conditions.length < 10 && <div><button type="button" className="ghost small" onClick={() => setDraft({ ...draft, conditions: [...draft.conditions, { field: fields[0] || '', op: 'equals', value: '' }] })}>Add a condition</button></div>}
          </div>

          <div className="stack">
            <strong>Then</strong>
            {draft.actions.map((a, i) => (
              <div key={i} className="card stack" style={{ padding: 12 }}>
                <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8 }}>
                  <select aria-label="Action" value={a.type} onChange={(e) => setDraft({ ...draft, actions: draft.actions.map((x, n) => (n === i ? newAction(e.target.value) : x)) })}>
                    <option value="notify">Notify people in ErpJoy</option>
                    {(pushover || a.type === 'pushover') && <option value="pushover">Send Pushover notification</option>}
                    <option value="webhook">Send to another app (webhook)</option>
                  </select>
                  {draft.actions.length > 1 && <button type="button" className="ghost small" onClick={() => setDraft({ ...draft, actions: draft.actions.filter((_, n) => n !== i) })}>Remove</button>}
                </div>
                {a.type === 'notify' ? (
                  <>
                    <fieldset style={{ border: 0, padding: 0, margin: 0 }}><legend className="small">Who</legend>
                      <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
                        {ROLES.map((r) => <label key={r} className="check"><input type="checkbox" checked={a.roles.includes(r)} onChange={(e) => setAct(i, { roles: e.target.checked ? [...a.roles, r] : a.roles.filter((x) => x !== r) })} /> Every {r}</label>)}
                      </div>
                      <select multiple aria-label="Or these people" value={a.users} onChange={(e) => setAct(i, { users: Array.from(e.target.selectedOptions).map((o) => o.value) })} style={{ marginTop: 6, minHeight: 70 }}>
                        {data.people.map((p) => <option key={p.id} value={p.id}>{p.email} ({p.role})</option>)}
                      </select>
                    </fieldset>
                    <label>Title<input required value={a.title} maxLength={200} placeholder="Invoice {{number}} is over 10,000" onChange={(e) => setAct(i, { title: e.target.value })} /></label>
                    <label>Message (optional)<input value={a.body} maxLength={500} onChange={(e) => setAct(i, { body: e.target.value })} /></label>
                    <p className="muted small" style={{ margin: 0 }}>Put a field in double braces to fill it in: {fields.slice(0, 6).map((f) => `{{${f}}}`).join(' ')}</p>
                  </>
                ) : a.type === 'pushover' ? (
                  <>
                    <label>Title<input required value={a.title} maxLength={250} placeholder="New ticket: {{record.subject}}" onChange={(e) => setAct(i, { title: e.target.value })} /></label>
                    <label>Message (optional)<input value={a.body} maxLength={1000} onChange={(e) => setAct(i, { body: e.target.value })} /></label>
                    <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
                      <label>How loud<select value={a.priority} onChange={(e) => setAct(i, { priority: Number(e.target.value) })}>{LOUDNESS.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
                      <label>When to send<select value={a.when} onChange={(e) => setAct(i, { when: e.target.value })}>{SEND_WHEN.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
                    </div>
                    <p className="muted small" style={{ margin: 0 }}>Put a field in double braces to fill it in: {fields.slice(0, 6).map((f) => `{{${f}}}`).join(' ')}</p>
                    <p className="muted small" style={{ margin: 0 }}>Set the account and working hours in <Link href="/dashboard/integrations/push-alerts">Push alerts</Link>.</p>
                  </>
                ) : (
                  <>
                    <label>Address<input required type="url" value={a.url} placeholder="https://hooks.example.com/getly" onChange={(e) => setAct(i, { url: e.target.value })} /></label>
                    <label>Signing secret {draft.has_secret ? '(saved; type a new one to change it)' : '(optional, 16+ characters)'}
                      <input type="password" autoComplete="new-password" value={draft.webhook_secret} onChange={(e) => setDraft({ ...draft, webhook_secret: e.target.value })} /></label>
                    <p className="muted small" style={{ margin: 0 }}>ErpJoy sends JSON with an X-Getly-Signature header: sha256= and the HMAC-SHA256 of the body with this secret.</p>
                  </>
                )}
              </div>
            ))}
            {draft.actions.length < 5 && <div><button type="button" className="ghost small" onClick={() => setDraft({ ...draft, actions: [...draft.actions, { type: 'notify', roles: ['owner'], users: [], title: '', body: '', link: '' }] })}>Add an action</button></div>}
          </div>

          <label className="check"><input type="checkbox" checked={draft.is_active} onChange={(e) => setDraft({ ...draft, is_active: e.target.checked })} /> On</label>
          {safety && <p className="muted small" style={{ margin: 0 }}>Safer: save it switched off, use Test run to see what it would do with recent real events, then turn it on. Every save is kept in History.</p>}
          <div className="row-actions">
            <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save workflow'}</button>
            <button type="button" className="ghost" onClick={() => setDraft(null)}>Cancel</button>
          </div>
        </form>
      )}

      {!draft && (
        <div className="card" style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
          <strong>Start from a template</strong>
          <select aria-label="Template" value="" onChange={(e) => {
            const t = WORKFLOW_TEMPLATES.find((x) => x.key === e.target.value);
            if (t) setDraft({ ...NEW, name: t.name, event_type: t.event_type, conditions: t.conditions, actions: t.actions, is_active: false });
          }}>
            <option value="">Choose a ready-made workflow…</option>
            {WORKFLOW_TEMPLATES.map((t) => <option key={t.key} value={t.key}>{t.group}: {t.name}. {t.why}</option>)}
          </select>
          <span className="muted small">Opens switched off so you can check it first.</span>
        </div>
      )}

      <div className="card table-wrap">
        {data.workflows.length === 0 ? <EmptyState compact title="No workflows yet" line="For example: when a quote is accepted, tell every admin." action={{ label: 'New workflow', onClick: () => setDraft({ ...NEW, is_active: !safety }) }} /> : (
          <table>
            <thead><tr><th>Workflow</th><th>When</th><th className="num">Runs</th><th>Last run</th><th /></tr></thead>
            <tbody>{data.workflows.map((w) => (
              <tr key={w.id}>
                <td>{w.name}{!w.is_active && <span className="badge void" style={{ marginLeft: 6 }}>Off</span>}{w.failed > 0 && <div className="error small">{w.failed} failed this week</div>}</td>
                <td className="small">{EVENT_LABEL[w.event_type] || w.event_type}{w.conditions.length ? ` · ${w.conditions.length} condition${w.conditions.length > 1 ? 's' : ''}` : ''}</td>
                <td className="num">{w.runs}</td>
                <td className="small">{w.last_run_at ? dateTime(w.last_run_at) : '—'}</td>
                <td className="num" style={{ whiteSpace: 'nowrap' }}>
                  <button type="button" className="ghost small" onClick={() => setDraft({ ...w, webhook_secret: '', actions: w.actions.map((a: any) => (a.type === 'notify' ? { roles: [], users: [], body: '', link: '', ...a } : a)) })}>Edit</button>
                  {safety && <button type="button" className="ghost small" onClick={() => setPanel({ kind: 'test', w })}>Test run</button>}
                  {safety && <button type="button" className="ghost small" onClick={() => setPanel({ kind: 'history', w })}>History</button>}
                  <button type="button" className="ghost small" disabled={busy} onClick={() => toggle(w)}>{w.is_active ? 'Turn off' : 'Turn on'}</button>
                  <button type="button" className="ghost small" disabled={busy} onClick={() => remove(w)}>Delete</button>
                </td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </div>

      {panel?.kind === 'history' && <WorkflowVersions workflowId={panel.w.id} name={panel.w.name} labels={LABELS} onClose={() => setPanel(null)} onRestored={load} />}
      {panel?.kind === 'test' && <WorkflowTestRun workflowId={panel.w.id} name={panel.w.name} labels={LABELS} onClose={() => { setPanel(null); setDescribeKey((k) => k + 1); }} />}

      {data.runs.length > 0 && (
        <div className="card">
          <h2>Recent runs</h2>
          <ul className="small">{data.runs.map((r, i) => (
            <li key={i}>{dateTime(r.at)} · {r.workflow}: {r.outcome === 'failed' ? <span className="error">failed, {r.detail?.error}</span>
              : (r.detail?.actions || []).map((a: any) => (a.type === 'notify' ? `notified ${a.people}` : a.type === 'pushover' ? (a.result === 'queued' ? 'sent to Pushover' : `Pushover: ${a.result}`) : `sent to ${a.url}`)).join(', ')}</li>
          ))}</ul>
        </div>
      )}
    </div>
  );
}
