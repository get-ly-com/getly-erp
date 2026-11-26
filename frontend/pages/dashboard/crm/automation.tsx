import { plainError } from '../../../lib/plainError';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import AutomationForm, { Starters, blankRule, eventFor } from '@/components/AutomationForm';
import CrmNav from '@/components/CrmNav';
import Drawer from '@/components/Drawer';
import { Facts, rowOpener } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/crm.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { confirmDialog } from '@/components/ConfirmDialog';

const ACTION_NAMES: Record<string, string> = { task: 'Task', alert: 'Alert', assign: 'Assign' };
const statusBadge: Record<string, string> = { done: 'won', failed: 'lost', skipped: '' };
const statusName: Record<string, string> = { done: 'Done', failed: 'Failed', skipped: 'Skipped' };

export default function Automation() {
  return <AppShell><AutomationApp /></AppShell>;
}

function AutomationApp() {
  const [data, setData] = useState<any>(null);
  const [editing, setEditing] = useState<any>(null);
  const [openId, setOpenId] = useState<string | null>(null);
  const [error, setError] = useState('');
  // Finished actions show as a toast
  const setNotice = (message: string) => { if (message) toast.success(message.replace(/\.$/, '')); };

  const load = async () => {
    try {
      setData(await api.get('/api/crm/automations'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const { busy, run: once } = useSubmit();
  // One action at a time, so a double click cannot repeat it
  const run = (action: () => Promise<unknown>, done = '') => once(async () => {
    try {
      await action();
      await load();
      setNotice(done);
    } catch (err: any) {
      setNotice('');
      setError(err.message);
    }
  });

  const remove = async (rule: any) => {
    if ((await confirmDialog(`Delete ${rule.name}? Tasks it already created stay.`))) {
      run(() => api.delete(`/api/crm/automations/${rule.id}`), 'Rule deleted.');
    }
  };

  const runNow = () => once(async () => {
    try {
      const { handled } = await api.post('/api/crm/automations/run', {});
      await load();
      toast.success('Checked now', { detail: `${handled} ${handled === 1 ? 'record' : 'records'} matched a time based rule.` });
    } catch (err: any) {
      setNotice('');
      setError(err.message);
    }
  });

  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <h1>Automation</h1>
        <div className="row-actions">
          <button disabled={busy} aria-busy={busy || undefined} onClick={runNow}>{busy ? 'Checking…' : 'Check now'}</button>
          <button className="primary" onClick={() => setEditing(blankRule)}>New rule</button>
        </div>
      </div>

      <p className="muted">Rules create tasks, send alerts and assign records for you. Alerts show under Alerts at the top of the page; nothing is emailed yet. Only owners and admins can change rules.</p>

      <ErrorNotice message={error} onRetry={load} />

      {!data && !error && <SkeletonTable rows={4} columns={5} />}

      {data && (
        <>
          {data.rules.length > 0 && (() => {
            const failing = data.rules.filter((rule: any) => Number(rule.failed_30) > 0);
            const broken = data.rules.filter((rule: any) => rule.event === 'deal_stage' && !rule.stage_id);
            return (
              <>
                <div className="stats">
                  <Stat label="Rules on" value={data.rules.filter((rule: any) => rule.enabled).length} note={`of ${data.rules.length}`} />
                  <Stat label="Runs, 30 days" value={data.rules.reduce((sum: number, rule: any) => sum + Number(rule.runs_30 || 0), 0)} />
                  <Stat label="Rules with failures" value={failing.length + broken.length} tone={failing.length + broken.length ? 'bad' : 'good'} note={failing.length + broken.length ? 'Open them to see why' : 'All running cleanly'} />
                </div>
                {(failing.length > 0 || broken.length > 0) && (
                  <div className={styles.attention} role="note">
                    <span className="grow"><strong>Check {[...failing, ...broken].map((rule: any) => rule.name).filter((v: string, i: number, a: string[]) => a.indexOf(v) === i).join(', ')}.</strong> {failing.length > 0 && 'Some runs failed in the last 30 days. '}{broken.length > 0 && 'A stage these rules watch was deleted.'}</span>
                  </div>
                )}
              </>
            );
          })()}
          <div className="card stack">
            <h2>Start from an example</h2>
            <Starters onChoose={setEditing} />
          </div>

          <div className="card table-wrap" aria-live="polite">
            <table>
              <thead><tr><th>Rule</th><th className={styles.hideSm}>When</th><th className={styles.hideSm}>Does</th><th className={styles.hideSm}>Last ran</th><th className="num">30 days</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {data.rules.length === 0 && (
                  <tr><td colSpan={6}><EmptyState compact icon="sparkle" title="No rules yet" line="Pick an example above, or make your own, and the busywork does itself."
                    action={{ label: 'New rule', onClick: () => setEditing(blankRule) }} /></td></tr>
                )}
                {data.rules.map((rule: any) => (
                  <tr key={rule.id} {...rowOpener(() => setOpenId(rule.id))} aria-label={`Open rule ${rule.name}`}>
                    <td className="wrap">{rule.name}{!rule.enabled && <span className="badge"> off</span>}</td>
                    <td className={`wrap ${styles.hideSm}`}>
                      {eventFor(rule.event)?.name}
                      {rule.event === 'deal_stage' && !rule.stage_id && <span className="late"> (its stage was deleted)</span>}
                    </td>
                    <td className={`wrap ${styles.hideSm}`}>{Array.from(new Set(rule.actions.map((action: any) => ACTION_NAMES[action.type]))).join(', ')}{rule.conditions && <span className="badge"> {rule.else_actions?.length ? 'if / otherwise' : 'with conditions'}</span>}</td>
                    <td className={styles.hideSm}>{rule.last_run ? formatDate(rule.last_run) : 'Not yet'}</td>
                    <td className="num">{rule.runs_30}{Number(rule.failed_30) > 0 && <span className="late"> ({rule.failed_30} failed)</span>}</td>
                    <td>
                      <div className="row-actions">
                        <button disabled={busy} aria-label={`${rule.enabled ? 'Turn off' : 'Turn on'} ${rule.name}`} onClick={() => run(() => api.post(`/api/crm/automations/${rule.id}/enabled`, { enabled: !rule.enabled }))}>{rule.enabled ? 'Turn off' : 'Turn on'}</button>
                        <button aria-label={`Edit ${rule.name}`} onClick={() => setEditing(rule)}>Edit</button>
                        <button className="danger" disabled={busy} aria-label={`Delete ${rule.name}`} onClick={() => remove(rule)}>Delete</button>
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div className="card">
            <h2>Task reminders</h2>
            <label className="check">
              <input
                type="checkbox"
                checked={Boolean(data.task_reminders)}
                onChange={(e) => run(() => api.post('/api/crm/automations/task-reminders', { enabled: e.target.checked }))}
              />
              Send each person one alert a day when they have tasks due or overdue
            </label>
          </div>

          <div className="card table-wrap">
            <h2>Recent runs</h2>
            <table>
              <thead><tr><th>Rule</th><th>Record</th><th>Result</th><th>When</th></tr></thead>
              <tbody>
                {data.runs.length === 0 && <tr><td colSpan={4}><EmptyState compact icon="inbox" title="Nothing has run yet" line="When a rule matches a record, what it did shows here." /></td></tr>}
                {data.runs.map((item: any) => (
                  <tr key={item.id}>
                    <td className="wrap">{item.rule_name}</td>
                    <td className="wrap">{item.link ? <Link href={item.link}>{item.record_name}</Link> : item.record_name}</td>
                    <td className="wrap"><span className={`badge ${statusBadge[item.status]}`}>{statusName[item.status]}</span>{item.error && <span className="muted"> {plainError(item.error)}</span>}</td>
                    <td>{formatDate(item.created_at)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}

      {(() => {
        const rule = data?.rules.find((item: any) => item.id === openId);
        const runs = rule ? data.runs.filter((item: any) => item.rule_name === rule.name).slice(0, 5) : [];
        return (
          <Drawer open={!!rule} title={rule?.name || ''} subtitle={rule ? eventFor(rule.event)?.name : ''} onClose={() => setOpenId(null)}
            footer={rule && (
              <div className="row-actions">
                <button disabled={busy} onClick={() => run(() => api.post(`/api/crm/automations/${rule.id}/enabled`, { enabled: !rule.enabled }))}>{rule.enabled ? 'Turn off' : 'Turn on'}</button>
                <button className="primary" onClick={() => { setOpenId(null); setEditing(rule); }}>Edit rule</button>
              </div>
            )}>
            {rule && (
              <div className="stack">
                <Facts items={[
                  ['Status', rule.enabled ? 'On' : 'Off'],
                  ['Does', Array.from(new Set(rule.actions.map((action: any) => ACTION_NAMES[action.type]))).join(', ') || '—'],
                  ['Conditions', rule.conditions ? (rule.else_actions?.length ? 'If / otherwise' : 'Yes') : 'None'],
                  ['Last ran', rule.last_run ? formatDate(rule.last_run) : 'Not yet'],
                  ['Runs in 30 days', `${rule.runs_30}${Number(rule.failed_30) > 0 ? `, ${rule.failed_30} failed` : ''}`]
                ]} />
                <h3>Recent runs</h3>
                {runs.length === 0 ? <EmptyState compact icon="inbox" title="No runs yet" line="This rule has not matched a record lately." /> : (
                  <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
                    {runs.map((item: any) => (
                      <li key={item.id}>
                        {item.link ? <Link href={item.link}>{item.record_name}</Link> : item.record_name}
                        {' '}<span className={`badge ${statusBadge[item.status]}`}>{statusName[item.status]}</span>
                        <span className="muted"> {formatDate(item.created_at)}</span>
                      </li>
                    ))}
                  </ul>
                )}
              </div>
            )}
          </Drawer>
        );
      })()}

      {editing && <AutomationForm initial={editing} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}
