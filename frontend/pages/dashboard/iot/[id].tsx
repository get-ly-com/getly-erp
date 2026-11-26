import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import AlertList from '@/components/IotAlerts';
import { DeviceForm, KeyModal, RuleForm } from '@/components/IotForms';
import { DeviceStatus, HistoryChart, KIND_LABELS, PracticeTag, ago, dateTime, metricLabel, ruleSentence, usePoll, useNow, withUnit } from '@/components/IotKit';
import IotNav from '@/components/IotNav';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import { count } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/iot.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function IotDevicePage() {
  return <AppShell><IotDeviceApp /></AppShell>;
}

type Range = '1h' | '6h' | '24h' | '7d' | '30d';
const RANGES: { key: Range; label: string }[] = [
  { key: '1h', label: '1 h' },
  { key: '6h', label: '6 h' },
  { key: '24h', label: '24 h' },
  { key: '7d', label: '7 days' },
  { key: '30d', label: '30 days' }
];

function IotDeviceApp() {
  const router = useRouter();
  const deviceId = queryId(router.query.id);
  const now = useNow();
  const [overview, setOverview] = useState<any>(null);
  const [detail, setDetail] = useState<any>(null);
  const [history, setHistory] = useState<any>(null);
  const [metric, setMetric] = useState('');
  const [range, setRange] = useState<Range>('24h');
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  const [ruleOpen, setRuleOpen] = useState<any>(null);
  const [newKey, setNewKey] = useState<string | null>(null);
  const { busy, run } = useSubmit();

  const loadDetail = async () => {
    if (!deviceId) return;
    try {
      const result = await rpc('iot', 'device_detail', { p_device: deviceId });
      setDetail(result);
      setError('');
      const metrics: any[] = result.device?.metrics || [];
      setMetric((current) => (current && metrics.some((m) => m.metric === current) ? current : metrics[0]?.metric || ''));
    } catch (err: any) {
      setError(err.message);
    }
  };

  const loadHistory = async () => {
    if (!deviceId || !metric) return;
    try {
      setHistory(await rpc('iot', 'history', { p_device: deviceId, p_metric: metric, p_range: range }));
    } catch (err: any) {
      toast.error('Could not load the chart', { detail: err.message });
    }
  };

  useEffect(() => {
    if (!deviceId) return;
    loadDetail();
    rpc('iot', 'overview').then(setOverview).catch(() => setOverview(null));
  }, [deviceId]);

  useEffect(() => {
    setHistory(null);
    loadHistory();
  }, [deviceId, metric, range]);

  usePoll(() => { loadDetail(); loadHistory(); }, 60000, [deviceId, metric, range]);

  const device = detail?.device;
  const manager = !!overview?.is_manager;
  const canEdit = !!overview?.can_edit;
  const metrics: any[] = device?.metrics || [];
  const current = metrics.find((m) => m.metric === metric);
  const openAlerts: any[] = (detail?.alerts || []).filter((a: any) => a.status !== 'resolved');
  const rules: any[] = detail?.rules || [];

  const limits = useMemo(() => rules
    .filter((r) => r.enabled && r.kind === 'threshold' && r.metric === metric)
    .map((r) => ({ value: Number(r.threshold), label: `${r.op === 'below' ? 'Below' : 'Above'} ${withUnit(r.threshold, current?.unit)}` })), [rules, metric, current]);

  const stats = useMemo(() => {
    const points: any[] = history?.points || [];
    if (!points.length) return null;
    const lo = Math.min(...points.map((p) => Number(p.min)));
    const hi = Math.max(...points.map((p) => Number(p.max)));
    const avg = points.reduce((sum, p) => sum + Number(p.avg), 0) / points.length;
    return { lo, hi, avg };
  }, [history]);

  if (!device) {
    return (
      <div className={`stack ${s.page}`}>
        <IotNav />
        {error ? (
          <>
            <ErrorNotice title="Could not open this device" message={error} onRetry={loadDetail} />
            <p><Link href="/dashboard/iot/devices">Back to devices</Link></p>
          </>
        ) : (
          <>
            <Skeleton width={260} height={28} />
            <SkeletonStats count={3} />
            <div className="card"><Skeleton height={220} /></div>
          </>
        )}
      </div>
    );
  }

  const act = (task: () => Promise<any>, done: string, detailText?: string) => run(async () => {
    try {
      await task();
      toast.success(done, detailText ? { detail: detailText } : undefined);
      await loadDetail();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const archive = async () => {
    if (device.active && !(await confirmDialog(`Archive ${device.name}? It stops taking readings and its open alerts close. Its history stays.`))) return;
    act(() => rpc('iot', 'set_device_active', { p_device: device.id, p_active: !device.active }),
      device.active ? 'Device archived' : 'Device restored', device.name);
  };

  const remove = async () => {
    if (!(await confirmDialog(`Delete ${device.name} for good? Its rules and alerts go too.`))) return;
    run(async () => {
      try {
        await rpc('iot', 'delete_device', { p_device: device.id });
        toast.success('Device deleted', { detail: device.name });
        router.push('/dashboard/iot/devices');
      } catch (err: any) {
        toast.error('Could not delete', { detail: err.message });
      }
    });
  };

  const rollKey = async () => {
    if (device.key_active && !(await confirmDialog('Make a new key? The current key stops working at once, so update the device straight after.'))) return;
    run(async () => {
      try {
        const result = await rpc('iot', 'roll_device_key', { p_device: device.id });
        setNewKey(result.key);
        await loadDetail();
      } catch (err: any) {
        toast.error('Could not make a key', { detail: err.message });
      }
    });
  };

  const revokeKey = async () => {
    if (!(await confirmDialog('Revoke the key? The device can no longer send readings until you make a new key.'))) return;
    act(() => rpc('iot', 'revoke_device_key', { p_device: device.id }), 'Key revoked', 'Readings sent with it are now refused.');
  };

  const simulate = () => act(async () => {
    const result = await rpc('iot', 'simulate', { p_device: device.id, p_hours: 6 });
    if (!Number(result.readings)) throw new Error('No practice readings were added. This kind of device may already have them.');
  }, 'Practice readings added', 'Six hours of made-up readings, marked Practice. Remove them from the overview.');

  const toggleRule = (rule: any) => act(() => rpc('iot', 'set_rule_enabled', { p_rule: rule.id, p_enabled: !rule.enabled }),
    rule.enabled ? 'Rule paused' : 'Rule turned on', rule.name);

  // The device page lists rules without their follow-up settings, so read the full rule first
  const editRule = (rule: any) => run(async () => {
    try {
      const all: any[] = await rpc('iot', 'rules_list');
      setRuleOpen(all.find((r) => r.id === rule.id) || rule);
    } catch (err: any) {
      toast.error('Could not open the rule', { detail: err.message });
    }
  });

  const neverSent = Number(device.readings_total) === 0;

  return (
    <div className={`stack ${s.page}`}>
      <IotNav />
      <header className={s.hero}>
        <div className={s.heroTop}>
          <div style={{ minWidth: 0 }}>
            <div className={s.crumbs}><Link href="/dashboard/iot/devices">Devices</Link><Icon name="chevron-right" size={12} /><span>{KIND_LABELS[device.kind] || device.kind}</span></div>
            <h1 className={s.heroTitle}>{device.name}</h1>
            <div className={s.facts}>
              <DeviceStatus status={device.status} />
              {device.simulated && <PracticeTag />}
              {(device.location_name || device.location_text) && (
                <span><Icon name="inventory" size={14} /><strong>{[device.location_name, device.location_text].filter(Boolean).join(' · ')}</strong></span>
              )}
              <span title={dateTime(device.last_seen_at)}><Icon name="clock" size={14} />{device.last_seen_at ? `Seen ${ago(device.last_seen_at, now).toLowerCase()}` : 'Never seen'}</span>
              <span><Icon name="analytics" size={14} />{count(detail.readings_24h)} readings in 24 h</span>
              {device.equipment_name && <span><Icon name="settings" size={14} />{device.equipment_name}</span>}
            </div>
          </div>
          {manager && (
            <div className={s.heroActions}>
              <button type="button" onClick={() => setEditing(true)}>Edit</button>
              <button type="button" disabled={busy} onClick={archive}>{device.active ? 'Archive' : 'Restore'}</button>
              {neverSent && <button type="button" className="danger" disabled={busy} onClick={remove}>Delete</button>}
            </div>
          )}
        </div>
        {device.notes && <p className={s.notes}>{device.notes}</p>}
      </header>

      {openAlerts.length > 0 && (
        <div className={`${s.banner} ${s.bannerBad}`} role="alert">
          <Icon name="warn" size={16} />
          <span><strong>{openAlerts.length === 1 ? '1 open alert.' : `${openAlerts.length} open alerts.`}</strong> {openAlerts[0].message}</span>
          <span className={s.bannerActions}><a href="#alerts" className="button small">See alerts</a></span>
        </div>
      )}

      {metrics.length === 0 ? (
        <div className="card">
          <EmptyState icon="clock" title="Waiting for the first reading"
            line={device.key_active
              ? 'Put the device key in the device and readings appear here within a minute. Lost the key? Make a new one below.'
              : 'This device has no working key. Make one below, then put it in the device.'}
            action={manager && device.active ? { label: busy ? 'Simulating…' : 'Simulate 6 hours', onClick: simulate } : undefined}
            secondary={{ label: 'How devices send data', href: '#key' }} />
        </div>
      ) : (
        <>
          <div className={s.metricPicker} role="tablist" aria-label="Metric" onKeyDown={(e) => {
            const at = metrics.findIndex((m) => m.metric === metric);
            const next = e.key === 'ArrowRight' || e.key === 'ArrowDown' ? at + 1 : e.key === 'ArrowLeft' || e.key === 'ArrowUp' ? at - 1 : e.key === 'Home' ? 0 : e.key === 'End' ? metrics.length - 1 : null;
            if (next == null) return;
            e.preventDefault();
            const i = (next + metrics.length) % metrics.length;
            setMetric(metrics[i].metric);
            (e.currentTarget.children[i] as HTMLElement | undefined)?.focus();
          }}>
            {metrics.map((m) => {
              const alerting = openAlerts.some((a) => a.metric === m.metric);
              return (
                <button key={m.metric} type="button" role="tab" aria-selected={metric === m.metric} tabIndex={metric === m.metric ? 0 : -1}
                  className={`${s.metricTab} ${alerting ? s.metricAlert : ''}`} onClick={() => setMetric(m.metric)}>
                  <span className={s.liveMetricName}>{metricLabel(m.metric)}{m.simulated && ' · practice'}</span>
                  <span className={s.liveValue}>{withUnit(m.value, m.unit)}</span>
                  <span className={s.tileNote}>{alerting ? 'Alert · ' : ''}{ago(m.ts, now)}</span>
                </button>
              );
            })}
          </div>

          <div className={`card ${s.chartCard}`}>
            <div className={s.chartTop}>
              <div>
                <h2 className={s.cardTitle}>{metricLabel(metric)}</h2>
                {stats && (
                  <p className={s.statLine}>
                    Low <b>{withUnit(stats.lo, history?.unit)}</b> · Average <b>{withUnit(stats.avg, history?.unit)}</b> · High <b>{withUnit(stats.hi, history?.unit)}</b>
                    {history?.simulated && <> · <PracticeTag /></>}
                  </p>
                )}
              </div>
              <Segmented label="Time range" size="sm" options={RANGES.map((r) => ({ value: r.key, label: r.label }))} value={range} onChange={setRange} />
            </div>
            {!history ? <Skeleton height={220} /> : history.points.length === 0 ? (
              <EmptyState compact icon="analytics" title="No readings in this time" line="Pick a longer range to see older readings."
                action={range !== '7d' ? { label: 'Show 7 days', onClick: () => setRange('7d') } : undefined} />
            ) : (
              <HistoryChart data={history} limits={limits} />
            )}
            {history && (
              <p className={s.chartFoot}>
                {history.source === 'hourly' ? 'Hourly averages' : `Averaged every ${Math.round(history.step_seconds / 60)} min`}. Updates every minute.
              </p>
            )}
          </div>
        </>
      )}

      <div className={s.columns}>
        <section className="card" aria-labelledby="rules-head">
          <div className={s.cardHead}>
            <h2 id="rules-head" className={s.cardTitle}>Rules</h2>
            {manager && device.active && <button type="button" className="small" onClick={() => setRuleOpen({})}><Icon name="plus" size={14} /> Add rule</button>}
          </div>
          {rules.length === 0 ? (
            <EmptyState compact icon="bell" title="Nothing is watching this device"
              line="Add a rule, like “temperature above 5 °C for 10 minutes”, and get an alert when it happens."
              action={manager && device.active ? { label: 'Add rule', onClick: () => setRuleOpen({}) } : undefined} />
          ) : (
            <ul className={s.ruleList}>
              {rules.map((rule) => (
                <li key={rule.id} className={rule.enabled ? '' : s.ruleOff}>
                  <div style={{ minWidth: 0 }}>
                    <strong>{rule.name}</strong>
                    <span className={s.ruleSentence}>{ruleSentence(rule, metrics.find((m) => m.metric === rule.metric)?.unit)}{rule.enabled ? '' : ' · paused'}</span>
                  </div>
                  {manager && (
                    <div className="row-actions">
                      <label className={s.switch} title={rule.enabled ? 'Pause rule' : 'Turn rule on'}>
                        <input type="checkbox" role="switch" aria-label={`${rule.name} is on`} checked={rule.enabled} disabled={busy} onChange={() => toggleRule(rule)} />
                        <span aria-hidden="true" />
                      </label>
                      <button type="button" className="ghost small" disabled={busy} onClick={() => editRule(rule)}>Edit</button>
                    </div>
                  )}
                </li>
              ))}
            </ul>
          )}
        </section>

        <section className="card" id="key" aria-labelledby="key-head">
          <div className={s.cardHead}>
            <h2 id="key-head" className={s.cardTitle}>Device key</h2>
            {device.key_active ? <span className="badge active">Working</span> : <span className="badge archived">{device.key_revoked_at ? 'Revoked' : 'No key'}</span>}
          </div>
          {device.simulated ? (
            <p className="muted">Practice devices make their own readings, so they have no key.</p>
          ) : (
            <>
              <p className={s.keyLine}>
                {device.key_prefix ? <code>{device.key_prefix}…</code> : <span className="muted">No key yet</span>}
                {device.key_created_at && <span className="muted"> · made {dateTime(device.key_created_at)}</span>}
                {device.key_revoked_at && <span className="muted"> · revoked {dateTime(device.key_revoked_at)}</span>}
              </p>
              <p className="muted">The full key was shown once when it was made. We keep only a fingerprint, so a lost key can’t be shown again; make a new one instead.</p>
              {manager && device.active && (
                <div className="form-actions" style={{ marginTop: 8 }}>
                  <button type="button" disabled={busy} onClick={rollKey}><Icon name="settings" size={14} /> {device.key_active ? 'Make a new key' : 'Make a key'}</button>
                  {device.key_active && <button type="button" className="danger" disabled={busy} onClick={revokeKey}>Revoke key</button>}
                </div>
              )}
            </>
          )}
        </section>
      </div>

      <section className="card" id="alerts" aria-labelledby="alerts-head" style={{ padding: 0 }}>
        <div className={s.cardHead} style={{ padding: '16px 18px 0' }}>
          <h2 id="alerts-head" className={s.cardTitle}>Recent alerts</h2>
          <Link href="/dashboard/iot/alerts" className={s.sectionLink}>All alerts <Icon name="chevron-right" size={12} /></Link>
        </div>
        {(detail.alerts || []).length === 0 ? (
          <EmptyState compact tone="done" icon="paid" title="No alerts" line={rules.length ? 'This device has stayed inside its limits.' : 'Alerts appear here once a rule is watching.'} />
        ) : (
          <AlertList alerts={detail.alerts} canAct={canEdit} onChanged={loadDetail} showDevice={false} now={now} />
        )}
      </section>

      {editing && (
        <DeviceForm device={device} locations={overview?.locations || []} equipment={overview?.equipment}
          onClose={() => setEditing(false)} onSaved={() => { setEditing(false); loadDetail(); }} />
      )}
      {ruleOpen && (
        <RuleForm rule={ruleOpen.id ? ruleOpen : undefined} deviceId={device.id}
          devices={(overview?.devices || [device]).map((d: any) => (d.id === device.id ? device : d))}
          maintenanceReady={overview?.maintenance_ready && !!device.equipment_id}
          onClose={() => setRuleOpen(null)} onSaved={() => { setRuleOpen(null); loadDetail(); }} />
      )}
      {newKey && <KeyModal deviceName={device.name} secret={newKey} onClose={() => setNewKey(null)} />}
    </div>
  );
}
