import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import AlertList from '@/components/IotAlerts';
import { usePoll, useNow } from '@/components/IotKit';
import IotNav from '@/components/IotNav';
import Icon from '@/components/Icon';
import Segmented from '@/components/ui/Segmented';
import { SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import s from '@/styles/iot.module.css';

export default function IotAlerts() {
  return <AppShell><IotAlertsApp /></AppShell>;
}

type Show = 'open' | 'acknowledged' | 'all';
const FILTERS: { key: Show; label: string }[] = [
  { key: 'open', label: 'Needs action' },
  { key: 'acknowledged', label: 'Acknowledged' },
  { key: 'all', label: 'All, last 200' }
];

function IotAlertsApp() {
  const now = useNow();
  const [role, setRole] = useState<any>(null);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [show, setShow] = useState<Show>('open');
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

  const unacked = all.filter((a) => a.status === 'open');
  const acked = all.filter((a) => a.status === 'acknowledged');
  const options = FILTERS.map((f) => ({
    value: f.key,
    label: f.key === 'open' ? `${f.label} (${unacked.length})` : f.key === 'acknowledged' ? `${f.label} (${acked.length})` : f.label
  }));
  const oldest = unacked.reduce<any>((o, a) => (!o || a.opened_at < o.opened_at ? a : o), null);
  const clear = () => { setShow('open'); setDevice(''); };

  return (
    <div className={`stack ${s.page}`}>
      <IotNav />
      {data && <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'alert' : 'alerts'} shown</p>}
      <div className="page-head">
        <div>
          <h1>Alerts</h1>
          <p className="muted">Acknowledge an alert to show someone is on it. Resolve it once it’s fixed.</p>
        </div>
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {data && (
        <div className={`${s.answer} ${unacked.length ? s.answerBad : acked.length ? s.answerWarn : ''}`}>
          <Icon name={unacked.length ? 'warn' : 'check'} size={20} />
          <span className={s.answerText}>
            <strong>{unacked.length ? `${unacked.length} ${unacked.length === 1 ? 'alert needs' : 'alerts need'} someone on it` : acked.length ? 'Someone is on every alert' : 'Nothing needs action'}</strong>
            <span>{unacked.length && oldest ? `Oldest: ${oldest.device_name || 'a device'}, opened ${new Date(oldest.opened_at).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })}.` : acked.length ? `${acked.length} acknowledged, waiting to be resolved.` : 'Every device is inside its limits right now.'}</span>
          </span>
        </div>
      )}

      <div className={s.toolbar}>
        <Segmented label="Show alerts" options={options} value={show} onChange={setShow} />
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
          {device ? (
            <EmptyState compact icon="search" title="No alerts for this device here" line="Pick another device or clear the filters."
              action={{ label: 'Clear filters', onClick: clear }} />
          ) : show === 'all' ? (
            <EmptyState icon="bell" title="No alerts yet" line="When a rule trips, the alert lands here and owners and admins get a notification."
              action={{ label: 'See rules', href: '/dashboard/iot/rules' }} />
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
