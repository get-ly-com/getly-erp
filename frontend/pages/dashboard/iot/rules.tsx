import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { RuleForm } from '@/components/IotForms';
import { PracticeTag, ago, ruleSentence, useNow } from '@/components/IotKit';
import IotNav from '@/components/IotNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/iot.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function IotRules() {
  return <AppShell><IotRulesApp /></AppShell>;
}

function IotRulesApp() {
  const router = useRouter();
  const now = useNow();
  const [overview, setOverview] = useState<any>(null);
  const [rules, setRules] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<any>(null);
  const [search, setSearch] = useState('');
  const [state, setState] = useState<'all' | 'alerting' | 'watching' | 'paused'>('all');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [info, list, extra, map] = await Promise.all([
        rpc('iot', 'overview'), rpc('iot', 'rules_list'), rpc<any[]>('iot', 'rules_extra'), rpc<any>('iot', 'map')
      ]);
      const more = new Map((extra || []).map((x: any) => [x.id, x]));
      setOverview({ ...info, geofences: map?.geofences || [], field_ready: !!map?.field_ready });
      setRules((list || []).map((r: any) => ({ ...r, ...(more.get(r.id) || {}) })));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const devices: any[] = overview?.devices || [];
  const unitOf = useMemo(() => {
    const map = new Map<string, string>();
    for (const d of devices) for (const m of d.metrics || []) if (m.unit) map.set(`${d.id}:${m.metric}`, m.unit);
    return (rule: any) => map.get(`${rule.device_id}:${rule.metric}`) || null;
  }, [devices]);
  const manager = !!overview?.is_manager;
  const words = search.trim().toLowerCase();
  const stateOf = (r: any) => (!r.enabled ? 'paused' : r.open_alert ? 'alerting' : 'watching');
  const shown = (rules || [])
    .filter((r) => state === 'all' || stateOf(r) === state)
    .filter((r) => !words || `${r.name} ${r.device_name} ${r.metric || ''}`.toLowerCase().includes(words));
  const alerting = (rules || []).filter((r) => stateOf(r) === 'alerting').length;
  const paused = (rules || []).filter((r) => !r.enabled).length;
  const watching = (rules || []).length - alerting - paused;
  const options = [
    { value: 'all' as const, label: `All (${(rules || []).length})` },
    { value: 'alerting' as const, label: `Alerting (${alerting})` },
    { value: 'watching' as const, label: `Watching (${watching})` },
    { value: 'paused' as const, label: `Paused (${paused})` }
  ];
  const unwatched = devices.filter((d) => d.active && !(rules || []).some((r) => r.device_id === d.id));

  const toggle = (rule: any) => run(async () => {
    try {
      await rpc('iot', 'set_rule_enabled', { p_rule: rule.id, p_enabled: !rule.enabled });
      toast.success(rule.enabled ? 'Rule paused' : 'Rule turned on', { detail: rule.name });
      await load();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const remove = async (rule: any) => {
    if (!(await confirmDialog(`Delete the rule "${rule.name}"? Its open alert closes. Past alerts stay.`))) return;
    run(async () => {
      try {
        await rpc('iot', 'delete_rule', { p_rule: rule.id });
        toast.success('Rule deleted', { detail: rule.name });
        await load();
      } catch (err: any) {
        toast.error('Could not delete', { detail: err.message });
      }
    });
  };

  // Opened from a device page with ?device=…
  useEffect(() => {
    if (overview && manager && typeof router.query.device === 'string' && router.query.new === '1') setOpen({ device_id: router.query.device });
  }, [overview]);

  return (
    <div className={`stack ${s.page}`}>
      <IotNav />
      <div className="page-head">
        <div>
          <h1>Rules</h1>
          <p className="muted">Tell us what “wrong” looks like. Every rule is checked once a minute and opens an alert when it trips.</p>
        </div>
        {manager && devices.length > 0 && <button className="primary" onClick={() => setOpen({})}><Icon name="plus" size={16} /> New rule</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {rules && rules.length > 0 && (
        <div className={`${s.answer} ${alerting ? s.answerBad : unwatched.length ? s.answerWarn : ''}`}>
          <Icon name={alerting || unwatched.length ? 'warn' : 'check'} size={20} />
          <span className={s.answerText}>
            <strong>{alerting ? `${alerting} ${alerting === 1 ? 'rule is' : 'rules are'} alerting now` : unwatched.length ? `${unwatched.length} active ${unwatched.length === 1 ? 'device has' : 'devices have'} no rule` : `${watching} ${watching === 1 ? 'rule is' : 'rules are'} watching, all quiet`}</strong>
            <span>{alerting ? 'Open the alerts to acknowledge or resolve them.' : unwatched.length ? `Nothing will warn you about ${unwatched.slice(0, 2).map((d) => d.name).join(' or ')}${unwatched.length > 2 ? ' and others' : ''}.` : paused ? `${paused} paused.` : 'Every rule is on.'}</span>
          </span>
          {alerting ? <Link href="/dashboard/iot/alerts" className="button small">See alerts</Link>
            : unwatched.length && manager ? <button type="button" className="small" onClick={() => setOpen({ device_id: unwatched[0].id })}>Add a rule for {unwatched[0].name}</button> : null}
        </div>
      )}

      {rules && rules.length > 0 && (
        <div className={s.toolbar}>
          <input type="search" aria-label="Search rules" placeholder="Search by rule, device or metric" value={search} onChange={(e) => setSearch(e.target.value)} />
          <span className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'rule' : 'rules'} shown</span>
          <Segmented label="Rule state" options={options} value={state} onChange={setState} />
        </div>
      )}

      {!rules ? (error ? null : <SkeletonTable rows={4} columns={5} />) : rules.length === 0 ? (
        <div className="card">
          <EmptyState icon="bell" title="No rules yet"
            line={devices.length ? 'Start with the one that matters most, like “Walk-in fridge temperature above 5 °C for 10 minutes”.' : 'Add a device first. Then make a rule to watch it.'}
            action={manager ? (devices.length ? { label: 'New rule', onClick: () => setOpen({}) } : { label: 'Add device', href: '/dashboard/iot/devices' }) : undefined} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="No rule matches this search and state." action={{ label: 'Clear filters', onClick: () => { setSearch(''); setState('all'); } }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr><th>Rule</th><th className={s.optCol}>Device</th><th>State</th><th className={s.optCol}>Then</th><th className={s.optCol}>Last check</th>{manager && <th><span className="sr-only">Actions</span></th>}</tr>
            </thead>
            <tbody>
              {shown.map((rule) => (
                <tr key={rule.id} className={rule.enabled ? '' : s.ruleOff}>
                  <td className="wrap">
                    <div className={s.deviceName}>
                      <strong>{rule.name} {rule.simulated && <PracticeTag />}</strong>
                      <span>{ruleSentence(rule, unitOf(rule))}</span>
                    </div>
                  </td>
                  <td className={`wrap ${s.optCol}`}><Link href={`/dashboard/iot/${rule.device_id}`}>{rule.device_name}</Link></td>
                  <td>
                    {!rule.enabled ? <span className="badge archived">Paused</span>
                      : rule.open_alert ? <Link href="/dashboard/iot/alerts" className="badge overdue">Alerting</Link>
                        : <span className="badge active">Watching</span>}
                  </td>
                  <td className={`wrap ${s.optCol}`}>
                    <span className={s.thenList}>
                      {rule.notify && <span><Icon name="bell" size={12} /> Notify</span>}
                      {rule.create_task && <span><Icon name="check" size={12} /> CRM task</span>}
                      {rule.create_maintenance && <span><Icon name="settings" size={12} /> Maintenance</span>}
                      {rule.create_field_job && <span><Icon name="settings" size={12} /> Field job</span>}
                      {!rule.notify && !rule.create_task && !rule.create_maintenance && !rule.create_field_job && <span className="muted">Alert only</span>}
                    </span>
                  </td>
                  <td className={s.optCol}>{rule.last_checked_at ? ago(rule.last_checked_at, now) : <span className="muted">Not yet</span>}</td>
                  {manager && (
                    <td>
                      <div className="row-actions">
                        <label className={s.switch} title={rule.enabled ? 'Pause rule' : 'Turn rule on'}>
                          <input type="checkbox" role="switch" aria-label={`${rule.name} is on`} checked={rule.enabled} disabled={busy} onChange={() => toggle(rule)} />
                          <span aria-hidden="true" />
                        </label>
                        <button type="button" className="ghost small" onClick={() => setOpen(rule)} aria-label={`Edit ${rule.name}`}>Edit</button>
                        <button type="button" className="ghost small danger" disabled={busy} onClick={() => remove(rule)} aria-label={`Delete ${rule.name}`}><Icon name="x" size={14} /></button>
                      </div>
                    </td>
                  )}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {open && overview && (
        <RuleForm rule={open.id ? open : undefined} deviceId={open.device_id} devices={devices}
          maintenanceReady={!!overview.maintenance_ready} geofences={overview.geofences} fieldReady={overview.field_ready}
          onClose={() => setOpen(null)} onSaved={() => { setOpen(null); load(); }} />
      )}
    </div>
  );
}
