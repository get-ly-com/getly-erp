import Link from 'next/link';
import { useEffect, useState } from 'react';
import { api } from '@/lib/api';
import s from '@/styles/projects.module.css';

// Goal totals and the goals that need attention. Drop it on any dashboard; pass a project id to narrow it.
export default function ProjectGoalsWidget({ projectId }: { projectId?: string }) {
  const [data, setData] = useState<any>(null);
  const [failed, setFailed] = useState(false);
  useEffect(() => {
    api.get(`/api/projects/goals/widget${projectId ? `?project=${projectId}` : ''}`).then(setData).catch(() => setFailed(true));
  }, [projectId]);
  if (failed) return <p className="muted" role="alert">Goals could not be loaded.</p>;
  if (!data) return <div className="card" aria-busy="true" style={{ padding: 12 }}>Loading goals…</div>;
  if (data.total === 0) return <div className="card" style={{ padding: 12 }}><b>Goals</b><p className="muted">No goals yet. <Link href="/dashboard/projects/goals">Set the first one</Link>.</p></div>;
  return (
    <section className="card" style={{ padding: 12 }} aria-label="Goals">
      <b>Goals</b>
      <div className={s.tiles} style={{ marginTop: 8 }}>
        <div className={s.tile}><span className={s.tileLabel}>On track</span><span className={s.tileValue}>{data.on_track}</span></div>
        <div className={`${s.tile} ${data.at_risk ? s.tileWarn : ''}`}><span className={s.tileLabel}>At risk</span><span className={s.tileValue}>{data.at_risk}</span></div>
        <div className={`${s.tile} ${data.behind ? s.tileBad : ''}`}><span className={s.tileLabel}>Behind</span><span className={s.tileValue}>{data.behind}</span></div>
        <div className={s.tile}><span className={s.tileLabel}>Done</span><span className={s.tileValue}>{data.done}</span></div>
      </div>
      {data.attention.length > 0 && (
        <ul style={{ margin: '8px 0 0', paddingLeft: 18 }}>
          {data.attention.map((g: any) => <li key={g.id}><Link href="/dashboard/projects/goals">{g.name}</Link> <span className="muted">· {g.progress}% · {g.status === 'behind' ? 'behind' : 'at risk'}</span></li>)}
        </ul>
      )}
    </section>
  );
}
