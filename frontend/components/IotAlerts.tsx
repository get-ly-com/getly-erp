import Link from 'next/link';
import { useState } from 'react';
import Icon from '@/components/Icon';
import { AlertStatus, PracticeTag, ago, dateTime, metricLabel } from '@/components/IotKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import s from '@/styles/iot.module.css';

// One alert per row, with Acknowledge ("someone is on it") and Resolve ("it's fixed").
// Used on the overview, the Alerts page and a device's page.
export default function AlertList({ alerts, canAct, onChanged, showDevice = true, now }: {
  alerts: any[];
  canAct?: boolean;
  onChanged: () => void;
  showDevice?: boolean;
  now?: number;
}) {
  const [busy, setBusy] = useState<string | null>(null);

  const act = async (alert: any, action: 'acknowledge_alert' | 'resolve_alert') => {
    if (busy) return;
    setBusy(alert.id);
    try {
      await rpc('iot', action, { p_alert: alert.id });
      toast.success(action === 'acknowledge_alert' ? 'Alert acknowledged' : 'Alert resolved', {
        detail: action === 'acknowledge_alert'
          ? 'The team can see someone is on it.'
          : 'If the reading is still out of range, a new alert opens on the next check.'
      });
      await onChanged();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    } finally {
      setBusy(null);
    }
  };

  return (
    <ul className={s.alerts}>
      {alerts.map((alert) => (
        <li key={alert.id} className={`${s.alert} ${s[`alert_${alert.status}`] || ''}`}>
          <span className={s.alertIcon} aria-hidden="true"><Icon name={alert.status === 'resolved' ? 'paid' : alert.kind === 'offline' ? 'clock' : 'warn'} size={16} /></span>
          <div className={s.alertBody}>
            <div className={s.alertTop}>
              <AlertStatus status={alert.status} />
              {alert.simulated && <PracticeTag />}
              <span className={s.alertWhen} title={dateTime(alert.opened_at)}>{ago(alert.opened_at, now)}</span>
            </div>
            <p className={s.alertMessage}>{alert.message}</p>
            <div className={s.alertMeta}>
              {showDevice && alert.device_id && (
                <Link href={`/saas/iot/${alert.device_id}`}><Icon name="monitor" size={13} />{alert.device_name || 'Device'}</Link>
              )}
              {alert.rule_name && <span><Icon name="bell" size={13} />{alert.rule_name}</span>}
              {alert.kind === 'threshold' && alert.metric && <span>{metricLabel(alert.metric)}</span>}
              {alert.status === 'acknowledged' && alert.acknowledged_at && (
                <span>Acknowledged {ago(alert.acknowledged_at, now)}{alert.acknowledged_by ? ` by ${alert.acknowledged_by}` : ''}</span>
              )}
              {alert.status === 'resolved' && alert.resolved_at && <span>Resolved {ago(alert.resolved_at, now)}</span>}
              {alert.follow_up === 'task' && <Link href="/saas/crm/tasks"><Icon name="check" size={13} />CRM task added</Link>}
              {alert.follow_up === 'maintenance' && <span><Icon name="settings" size={13} />Maintenance requested</span>}
              {alert.follow_up_note && <span className={s.alertNote}>{alert.follow_up_note}</span>}
            </div>
          </div>
          {canAct && alert.status !== 'resolved' && (
            <div className={s.alertActions}>
              {alert.status === 'open' && (
                <button type="button" className="small" disabled={busy === alert.id} onClick={() => act(alert, 'acknowledge_alert')}>Acknowledge</button>
              )}
              <button type="button" className="small" disabled={busy === alert.id} onClick={() => act(alert, 'resolve_alert')}>
                <Icon name="check" size={14} /> Resolve
              </button>
            </div>
          )}
        </li>
      ))}
    </ul>
  );
}
