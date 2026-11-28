// Device health check (migration 1597): how steadily the device reports, and whether the last
// 24 hours look unusual against the device's own history. Rules only, no AI.
// Hides itself if the check is not available, so the page is unchanged until the migration is applied.
import { useEffect, useState } from 'react';
import { PracticeTag, dateTime, metricLabel, withUnit } from '@/components/IotKit';
import { rpc } from '@/lib/db';
import s from '@/styles/iot.module.css';

const STATUS: Record<string, { label: string; badge: string }> = {
  unusual: { label: 'Unusual', badge: 'overdue' },
  normal: { label: 'Normal', badge: 'active' },
  not_enough_history: { label: 'Learning', badge: 'archived' },
  no_recent_readings: { label: 'No readings in 24 h', badge: 'archived' }
};

function explain(m: any) {
  const band = `normal band ${withUnit(m.band_low, m.unit)} to ${withUnit(m.band_high, m.unit)}`;
  switch (m.status) {
    case 'unusual':
      return `${m.outside} of the last ${m.recent_hours} hourly averages fell outside its ${band}. Furthest: ${withUnit(m.extreme, m.unit)} at ${dateTime(m.extreme_at)}.`;
    case 'normal':
      return `All ${m.recent_hours} hourly averages in the last 24 h stayed inside its ${band}.`;
    case 'not_enough_history':
      return `Needs 48 hours of history before the last day can be compared; it has ${m.base_hours || 0}.`;
    default:
      return `No readings in the last 24 h. Its ${band}.`;
  }
}

export default function DeviceHealth({ deviceId, refreshKey }: { deviceId: string; refreshKey?: any }) {
  const [data, setData] = useState<any>(null);

  useEffect(() => {
    let live = true;
    rpc('iot', 'device_health', { p_device: deviceId })
      .then((result) => { if (live) setData(result); })
      .catch(() => { if (live) setData(null); });
    return () => { live = false; };
  }, [deviceId, refreshKey]);

  if (!data) return null;
  const rep = data.reporting || {};
  const metrics: any[] = data.metrics || [];
  const gaps: any[] = rep.gaps || [];

  return (
    <section className="card" aria-labelledby="health-head">
      <div className={s.cardHead}>
        <h2 id="health-head" className={s.cardTitle}>Health check</h2>
        {data.simulated && <PracticeTag />}
      </div>

      <p className={s.statLine}>
        {rep.hours > 0
          ? <>Sent readings in <b>{rep.hours_with_readings}</b> of the last <b>{rep.hours}</b> hours ({rep.pct}%){rep.hours < 168 ? ', counted from when it was added' : ''}.</>
          : 'Added less than an hour ago, so there is nothing to count yet.'}
      </p>
      {gaps.length > 0 && (
        <p className={s.statLine}>
          Longest {gaps.length === 1 ? 'gap' : 'gaps'}: {gaps.map((g) => `${g.hours} h from ${dateTime(g.from)}`).join(' · ')}
        </p>
      )}

      {metrics.length > 0 && (
        <ul className={s.ruleList} style={{ marginTop: 10 }}>
          {metrics.map((m) => {
            const st = STATUS[m.status] || STATUS.no_recent_readings;
            return (
              <li key={m.metric}>
                <div style={{ minWidth: 0 }}>
                  <strong>{metricLabel(m.metric)}</strong>
                  <span className={s.ruleSentence}>{explain(m)}</span>
                </div>
                <span className={`badge ${st.badge}`}>{st.label}</span>
              </li>
            );
          })}
        </ul>
      )}
      <p className={s.chartFoot} style={{ marginTop: 8 }}>
        Normal band = average of its hourly readings over the 30 days before the last 24 h, plus or minus 3 standard deviations. A rule still decides when to alert.
      </p>
    </section>
  );
}
