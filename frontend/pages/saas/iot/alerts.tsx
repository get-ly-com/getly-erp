import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import AlertList from '@/components/IotAlerts';
import { usePoll, useNow } from '@/components/IotKit';
import IotNav from '@/components/IotNav';
import { SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import s from '@/styles/iot.module.css';

export default function IotAlerts() {
  return <AppShell><IotAlertsApp /></AppShell>;
}

const FILTERS = [
  { key: 'open', label: 'Needs action' },
  { key: 'acknowledged', label: 'Acknowledged' },
  { key: 'all', label: 'All, last 200' }
];

function IotAlertsApp() {
  const now = useNow();
  const [role, setRole] = useState<any>(null);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [show, setShow] = useState('open');
  const [device, setDevice] = useState('');

  const load = async () => {
    try {
      setData(await rpc('iot', 'alerts_list', { p_status: show === 'all' ? 'all' : 'open' }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    rpc('iot', 'overview').then(setRole).catch(() => setRole(null));
  }, []);
  useEffect(() => {
    setData(null);
    load();
  }, [show]);
  usePoll(load, 30000, [show]);

  const all: any[] = data?.alerts || [];
  const devices = useMemo(() => Array.from(new Map(all.map((a) => [a.device_id, a.device_name])).entries()), [all]);
  const shown = all
    .filter((a) => (show === 'open' ? a.status === 'open' : show === 'acknowledged' ? a.status === 'acknowledged' : true))
    .filter((a) => !device || a.device_id === device);

  return (
    <div className="stack">
      <IotNav />
      {data && <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'alert' : 'alerts'} shown</p>}
      <div className="page-head">
        <div>
          <h1>Alerts</h1>
          <p className="muted">Acknowledge an alert to show someone is on it. Resolve it once it’s fixed.</p>
        </div>
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      <div className={s.toolbar}>
        <div className={s.segmented} role="group" aria-label="Show">
          {FILTERS.map((item) => (
            <button key={item.key} type="button" aria-pressed={show === item.key} onClick={() => setShow(item.key)}>{item.label}</button>
          ))}
        </div>
        {devices.length > 1 && (
          <select aria-label="Device" value={device} onChange={(e) => setDevice(e.target.value)} className={s.toolbarSelect}>
            <option value="">All devices</option>
            {devices.map(([id, name]) => <option key={id} value={id}>{name}</option>)}
          </select>
        )}
        {data && <span className={s.toolbarEnd}>{data.open} not resolved</span>}
      </div>

      {!data ? (error ? null : <SkeletonTable rows={3} columns={3} />) : shown.length === 0 ? (
        <div className="card">
          {show === 'all' ? (
            <EmptyState icon="bell" title="No alerts yet" line="When a rule trips, the alert lands here and owners and admins get a notification."
              action={{ label: 'See rules', href: '/saas/iot/rules' }} />
          ) : (
            <EmptyState tone="done" icon="paid" title={show === 'open' ? 'Nothing needs action' : 'Nothing acknowledged'}
              line="Every device is inside its limits right now." secondary={{ label: 'Show all alerts', onClick: () => setShow('all') }} />
          )}
        </div>
      ) : (
        <div className="card" style={{ padding: 0 }}>
          <AlertList alerts={shown} canAct={!!role?.can_edit} onChanged={load} now={now} />
        </div>
      )}
    </div>
  );
}
