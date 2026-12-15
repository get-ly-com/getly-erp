import NewTag from '@/components/NewTag';
// Project Profit Guard (migration 5860): active projects whose cost is running ahead of the work done, with the driver.
// Rules only, no AI. Managers only (it shows costs); hides itself for anyone else, before 5860 is applied, or when
// every project is on track or cannot be judged.
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

type Verdict = 'over' | 'at_risk' | 'watch' | 'on_track' | 'unknown';
type Row = {
  id: string; number: string; name: string; verdict: Verdict; driver: string | null; sentence: string;
  progress_pct: number | null; burn_pct: number | null; projected_final: number | null; budget: number | null; basis: 'money' | 'hours' | null;
  projected_margin_pct: number | null; planned_margin_pct: number | null;
};
type Guard = {
  currency: string; active_projects: number; rows: Row[];
  counts: { over: number; at_risk: number; watch: number; on_track: number; unknown: number };
};

const LABEL: Record<Verdict, string> = { over: 'Over budget', at_risk: 'At risk', watch: 'Watch', on_track: 'On track', unknown: 'Cannot judge' };
const COLOR: Record<Verdict, string> = { over: 'var(--danger, #b42318)', at_risk: 'var(--danger, #b42318)', watch: 'var(--warn, #b54708)', on_track: 'var(--ok, #067647)', unknown: 'var(--muted, #667085)' };

export default function ProjectProfitGuard({ tenant }: { tenant?: string }) {
  const [g, setG] = useState<Guard | null>(null);

  useEffect(() => {
    let live = true;
    setG(null);
    rpc<Guard>('projects', 'profit_guard').then((d) => live && setG(d)).catch(() => live && setG(null));
    return () => { live = false; };
  }, [tenant]);

  if (!g || !g.rows.some((r) => r.verdict !== 'unknown')) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, g.currency);
  const flagged = g.counts.over + g.counts.at_risk;

  return (
    <section className="card stack" id="profit-guard" aria-label="Project profit guard">
      <span><NewTag /><span className="muted">Project profit guard</span></span>
      <strong style={{ fontSize: 20 }}>
        {flagged ? `${flagged} project${flagged === 1 ? '' : 's'} spending faster than the work is getting done` : `${g.counts.watch} to watch, none at risk`}
      </strong>
      <ul style={{ margin: 0, padding: 0, listStyle: 'none', display: 'grid', gap: 'var(--s-3, 12px)' }}>
        {g.rows.map((r) => (
          <li key={r.id} style={{ display: 'grid', gap: 2 }}>
            <span>
              <Link href={`/dashboard/projects/${r.id}`}><b>{r.name}</b></Link>{' '}
              <span style={{ color: COLOR[r.verdict], fontWeight: 600 }}>{LABEL[r.verdict]}</span>
            </span>
            {r.progress_pct != null && r.burn_pct != null && (
              <span className="muted" style={{ margin: 0 }}>
                {Math.round(r.burn_pct)}% of the {r.basis} budget used, {Math.round(r.progress_pct)}% of the work done
                {r.projected_final != null && r.basis === 'money' ? ` · heading for ${m(r.projected_final)} against ${m(r.budget || 0)}` : ''}
                {r.projected_margin_pct != null && r.planned_margin_pct != null ? ` · margin ${Math.round(r.projected_margin_pct)}% (planned ${Math.round(r.planned_margin_pct)}%)` : ''}
              </span>
            )}
            {r.driver && <span style={{ margin: 0 }}>{r.driver}</span>}
          </li>
        ))}
      </ul>
      <p className="muted" style={{ margin: 0 }}>
        {g.counts.on_track} of {g.active_projects} active projects are on track. Progress comes from milestones reached, else tasks done.
      </p>
    </section>
  );
}
