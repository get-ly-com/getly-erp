import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import AlertList from '@/components/IotAlerts';
import { DeviceForm, KeyModal } from '@/components/IotForms';
import { DeviceStatus, KIND_LABELS, PracticeTag, Sparkline, ago, metricLabel, usePoll, useNow, withUnit } from '@/components/IotKit';
import IotNav from '@/components/IotNav';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { count } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/iot.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function IotOverview() {
  return <AppShell><IotOverviewApp /></AppShell>;
}

// Alerting first, then offline, then the rest by name
const rank = (d: any) => (d.open_alerts > 0 ? 0 : d.status === 'offline' ? 1 : d.status === 'waiting' ? 2 : 3);

function IotOverviewApp() {
  const router = useRouter();
  const now = useNow();
  const [overview, setOverview] = useState<any>(null);
  const [tiles, setTiles] = useState<any>(null);
  const [summary, setSummary] = useState<any>(null);
  const [alerts, setAlerts] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [newKey, setNewKey] = useState<{ id: string; key: string; name: string } | null>(null);
  const { busy, run } = useSubmit();

  const loadLive = async () => {
    try {
      const [live, open] = await Promise.all([rpc('iot', 'tiles'), rpc('iot', 'alerts_list', { p_status: 'open' })]);
      setTiles(live);
      setAlerts(open.alerts || []);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  const load = async () => {
    try {
      const [info, totals] = await Promise.all([rpc('iot', 'overview'), rpc('iot', 'summary')]);
      setOverview(info);
      setSummary(totals);
      await loadLive();
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);
  // Live tiles refresh every 30 seconds while the tab is open
  usePoll(loadLive, 30000);

  const devices: any[] = useMemo(() => (tiles?.devices || []).slice().sort((a: any, b: any) => rank(a) - rank(b) || a.name.localeCompare(b.name)), [tiles]);
  const manager = !!overview?.is_manager;
  const canEdit = !!overview?.can_edit;
  const counts = useMemo(() => {
    const out = { online: 0, offline: 0, waiting: 0 } as Record<string, number>;
    for (const d of devices) out[d.status] = (out[d.status] || 0) + 1;
    return out;
  }, [devices]);
  const practice = overview?.simulated || {};
  const hasPractice = Number(practice.devices) > 0 || Number(practice.readings) > 0;

  // With no devices this makes three practice devices. After that it only tops up the practice
  // devices, so real devices never get simulated readings mixed into their history.
  const simulate = () => run(async () => {
    try {
      const targets = devices.filter((d) => d.simulated).map((d) => d.id);
      const results = targets.length
        ? await Promise.all(targets.map((id) => rpc('iot', 'simulate', { p_device: id, p_hours: 6 })))
        : [await rpc('iot', 'simulate', { p_device: null, p_hours: 24 })];
      const readings = results.reduce((sum, r) => sum + Number(r.readings || 0), 0);
      const made = results.reduce((sum, r) => sum + Number(r.devices_added || 0), 0);
      toast.success('Practice readings added', {
        detail: `${count(readings)} readings${made ? ` from ${made} practice devices` : ''}. Rules are checked within a minute.`
      });
      await load();
    } catch (err: any) {
      toast.error('Could not simulate readings', { detail: err.message });
    }
  });

  const purge = async () => {
    if (!(await confirmDialog('Remove all practice devices, readings, rules and alerts? Real devices and their readings stay.'))) return;
    run(async () => {
      try {
        const result = await rpc('iot', 'purge_simulated');
        toast.success('Practice data removed', { detail: `${count(result.readings)} readings, ${count(result.alerts)} alerts and ${count(result.devices)} devices` });
        await load();
      } catch (err: any) {
        toast.error('Could not remove practice data', { detail: err.message });
      }
    });
  };

  const loading = !overview || !tiles;

  const alerting = devices.filter((d) => d.open_alerts > 0);
  const offline = devices.filter((d) => !(d.open_alerts > 0) && d.status === 'offline');
  const attention = alerting.length + offline.length;
  const firstAttention = alerting[0] || offline[0];

  return (
    <div className={`stack ${s.page}`}>
      <IotNav />
      <div className="page-head">
        <div>
          <h1>Devices</h1>
          <p className="muted">Live readings from your sensors, fridges and vans, and an alert the moment something drifts.</p>
        </div>
        {manager && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> Add device</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {hasPractice && manager && (
        <div className={s.banner} role="status">
          <Icon name="sparkle" size={16} />
          <span><strong>Practice data is on.</strong> {count(practice.readings)} simulated readings{Number(practice.devices) ? ` and ${practice.devices} practice devices` : ''}. They are marked Practice and never count in reports.</span>
          <span className={s.bannerActions}>
            {devices.some((d) => d.simulated) && <button type="button" className="small" disabled={busy} onClick={simulate}>Refresh readings</button>}
            <button type="button" className="small danger" disabled={busy} onClick={purge}>Remove practice data</button>
          </span>
        </div>
      )}

      {loading ? (error ? null : <><SkeletonStats count={4} /><div className={s.liveGrid}>{[0, 1, 2].map((n) => <div key={n} className={s.liveTile}><Skeleton width="60%" height={14} /><Skeleton width="40%" height={28} /><Skeleton height={32} /></div>)}</div></>) : devices.length === 0 ? (
        <div className="card">
          <EmptyState icon="monitor" title="No devices yet"
            line={manager ? 'Add a sensor, fridge probe or van tracker and its readings show up here live. Not ready? Try it with practice data first.' : 'When an owner or admin adds devices, their live readings show up here.'}
            action={manager ? { label: 'Add device', onClick: () => setAdding(true) } : undefined}
            secondary={manager ? { label: busy ? 'Simulating…' : 'Simulate readings', onClick: simulate } : undefined} />
        </div>
      ) : (
        <>
          <div className={`${s.answer} ${alerting.length ? s.answerBad : offline.length ? s.answerWarn : ''}`} role="status" aria-live="polite" aria-atomic="true">
            <Icon name={attention ? 'warn' : 'check'} size={20} />
            <span className={s.answerText}>
              {attention ? (
                <>
                  <strong>{attention === 1 ? '1 device needs attention' : `${attention} devices need attention`}</strong>
                  <span>{[alerting.length && `${alerting.length} with an open alert`, offline.length && `${offline.length} offline`].filter(Boolean).join(' · ')}{firstAttention ? `. Start with ${firstAttention.name}.` : ''}</span>
                </>
              ) : (
                <>
                  <strong>All {devices.length} {devices.length === 1 ? 'device is' : 'devices are'} fine</strong>
                  <span>{counts.waiting ? `${counts.waiting} still waiting for a first reading. ` : ''}No open alerts, nothing offline.</span>
                </>
              )}
            </span>
            {firstAttention && <Link href={`/dashboard/iot/${firstAttention.id}`} className="button small">Open {firstAttention.name}</Link>}
          </div>

          <div className={s.tiles}>
            <Link href="/dashboard/iot/devices" className={s.tile}>
              <span className={s.tileLabel}><Icon name="monitor" size={15} /> Online now</span>
              <span className={s.tileValue}>{counts.online} <small>of {devices.length}</small></span>
              <div className={s.split} aria-hidden="true">
                {counts.online > 0 && <span style={{ flexGrow: counts.online, background: 'var(--good)' }} />}
                {counts.offline > 0 && <span style={{ flexGrow: counts.offline, background: 'var(--warn)' }} />}
                {counts.waiting > 0 && <span style={{ flexGrow: counts.waiting, background: 'var(--faint)' }} />}
              </div>
              <span className={s.tileNote}>{counts.offline} offline · {counts.waiting} waiting for data</span>
            </Link>
            <Link href="/dashboard/iot/alerts" className={`${s.tile} ${alerts?.length ? s.tileBad : ''}`}>
              <span className={s.tileLabel}><Icon name="warn" size={15} /> Open alerts</span>
              <span className={s.tileValue}>{alerts?.length ?? '—'}</span>
              <span className={s.tileNote}>{summary?.alerts?.last_7_days ?? 0} opened in the last 7 days</span>
            </Link>
            <div className={s.tile}>
              <span className={s.tileLabel}><Icon name="analytics" size={15} /> Readings in 24 hours</span>
              <span className={s.tileValue}>{count(summary?.readings_24h)}</span>
              <span className={s.tileNote}>Real readings only</span>
            </div>
            <Link href="/dashboard/iot/rules" className={s.tile}>
              <span className={s.tileLabel}><Icon name="bell" size={15} /> Rules watching</span>
              <span className={s.tileValue}>{overview.rules}</span>
              <span className={s.tileNote}>Checked every minute</span>
            </Link>
          </div>

          <div className={s.sectionHead}>
            <h2>Live</h2>
            <span className={s.liveNote}><i className={s.pulse} aria-hidden="true" />Updated {ago(tiles.at, now).toLowerCase()}</span>
          </div>
          <div className={s.liveGrid}>
            {devices.map((device) => <LiveTile key={device.id} device={device} now={now} onOpen={() => router.push(`/dashboard/iot/${device.id}`)} />)}
          </div>

          <div className={s.sectionHead}>
            <h2>Needs attention</h2>
            {alerts && alerts.length > 0 && <Link href="/dashboard/iot/alerts" className={s.sectionLink}>All alerts <Icon name="chevron-right" size={12} /></Link>}
          </div>
          {alerts && alerts.length === 0 ? (
            <div className="card"><EmptyState compact tone="done" icon="paid" title="All clear" line="Every reading is inside its limits." action={overview.rules ? undefined : manager ? { label: 'Add a rule', href: '/dashboard/iot/rules' } : undefined} /></div>
          ) : alerts ? (
            <div className="card" style={{ padding: 0 }}><AlertList alerts={alerts.slice(0, 5)} canAct={canEdit} onChanged={loadLive} now={now} /></div>
          ) : null}
        </>
      )}

      {adding && overview && (
        <DeviceForm locations={overview.locations || []} equipment={overview.equipment} onClose={() => setAdding(false)}
          onSaved={(result) => { setAdding(false); setNewKey({ id: result.id, key: result.key, name: result.name }); }} />
      )}
      {newKey && (
        <KeyModal deviceName={newKey.name} secret={newKey.key}
          onClose={() => { const id = newKey.id; setNewKey(null); router.push(`/dashboard/iot/${id}`); }} />
      )}
    </div>
  );
}

function LiveTile({ device, now, onOpen }: { device: any; now: number; onOpen: () => void }) {
  const alerting = device.open_alerts > 0;
  const tone = alerting ? s.isAlert : device.status === 'offline' ? s.isOffline : device.status === 'waiting' ? s.isWaiting : s.isOnline;
  const metrics: any[] = device.metrics || [];
  return (
    <div className={`${s.liveTile} ${tone}`} onClick={onOpen}>
      <div className={s.liveHead}>
        <div style={{ minWidth: 0 }}>
          <Link href={`/dashboard/iot/${device.id}`} className={s.liveName} onClick={(e) => e.stopPropagation()}>{device.name}</Link>
          <span className={s.liveWhere}>{[KIND_LABELS[device.kind], device.location].filter(Boolean).join(' · ')}</span>
        </div>
        <span className={s.statusDot} aria-hidden="true" />
      </div>
      {metrics.length === 0 ? (
        <p className={s.liveEmpty}>Waiting for the first reading</p>
      ) : (
        <div className={s.liveMetrics}>
          {metrics.slice(0, 3).map((m) => (
            <div key={m.metric} className={`${s.liveMetric} ${m.alert ? s.metricAlert : ''}`}>
              <span className={s.liveMetricName}>{metricLabel(m.metric)}</span>
              <span className={s.liveValue}>{withUnit(m.value, m.unit)}</span>
              <Sparkline values={m.spark} alert={m.alert} label={`${metricLabel(m.metric)}, last 6 hours`} />
            </div>
          ))}
        </div>
      )}
      <div className={s.liveFoot}>
        {alerting ? <span className="badge overdue">Alert</span> : <DeviceStatus status={device.status} />}
        <span>{device.last_seen_at ? `Seen ${ago(device.last_seen_at, now).toLowerCase()}` : 'Never seen'}</span>
        {device.simulated && <PracticeTag />}
        {alerting && <span className={s.alertCount}><Icon name="warn" size={12} /> {device.open_alerts} open</span>}
        {metrics.length > 3 && <span>+{metrics.length - 3} more</span>}
      </div>
    </div>
  );
}
