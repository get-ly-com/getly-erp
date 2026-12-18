// Knowledge base analytics (Confluence-style) and search filters. Rules only, no AI. Migration 8475:
//   docs.kb_page_analytics  - one page: views per day for 30 days, unique viewers, who viewed (editors only)
//   docs.kb_insights        - popular pages (30 days) and pages nobody has read in 90 days
//   docs.kb_search_filtered - search by words plus space, label, author and last updated
import { useEffect, useState } from 'react';
import Drawer from '@/components/Drawer';
import { DocsIcon, ago } from '@/components/DocsUi';
import type { Space } from '@/components/KbCollab';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import d from '@/styles/docs.module.css';

type Day = { day: string; views: number; viewers: number };
type PageStats = {
  days: Day[]; views_30: number; viewers_30: number; views_all: number; viewers_all: number; can_see_people: boolean;
  people: { user_id: string; views: number; first_viewed_at: string; last_viewed_at: string }[];
};
type Insights = {
  popular: { id: string; title: string; icon: string; views: number; viewers: number }[];
  unread: { id: string; title: string; icon: string; updated_at: string; last_viewed_at: string | null }[];
  unread_count: number;
};

const NOT_READY = 'Page analytics will show here once the latest database update is applied.';
const friendly = (err: any) => (/kb_page_analytics|kb_insights|kb_search_filtered|PGRST202|Could not find the function/i.test(String(err?.message || err?.code)) ? NOT_READY : err?.message || 'Could not load');

// 30 small bars, one per day; the tallest is the busiest day
function DayBars({ days }: { days: Day[] }) {
  const top = Math.max(1, ...days.map((x) => x.views));
  return (
    <figure style={{ margin: 0 }}>
      <div role="img" aria-label={`Views per day for the last 30 days. Busiest day: ${top} views.`}
        style={{ display: 'flex', alignItems: 'flex-end', gap: 2, height: 90, borderBottom: '1px solid var(--border, #ddd)' }}>
        {days.map((x) => (
          <div key={x.day} title={`${formatDate(x.day)}: ${x.views} views, ${x.viewers} ${x.viewers === 1 ? 'person' : 'people'}`}
            style={{ flex: 1, height: `${Math.max(x.views ? 4 : 1, (x.views / top) * 100)}%`, background: x.views ? 'var(--accent, #2f6feb)' : 'var(--border, #e5e5e5)', borderRadius: '2px 2px 0 0' }} />
        ))}
      </div>
      <figcaption className="muted" style={{ display: 'flex', justifyContent: 'space-between', fontSize: 12, marginTop: 4 }}>
        <span>{days[0] ? formatDate(days[0].day) : ''}</span><span>Today</span>
      </figcaption>
    </figure>
  );
}

export function PageAnalytics({ pageId, pageTitle, people }: { pageId: string; pageTitle: string; people: Map<string, string> }) {
  const [open, setOpen] = useState(false);
  const [stats, setStats] = useState<PageStats | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!open) return;
    setStats(null); setError('');
    rpc<PageStats>('docs', 'kb_page_analytics', { p_page: pageId }).then(setStats).catch((err) => setError(friendly(err)));
  }, [open, pageId]);

  return (
    <>
      <button type="button" onClick={() => setOpen(true)}><DocsIcon name="history" size={15} /> Analytics</button>
      <Drawer open={open} title="Page analytics" subtitle={pageTitle} onClose={() => setOpen(false)}>
        {error ? <p className="muted">{error}</p> : !stats ? <p className="muted" role="status">Loading…</p> : (
          <div className="stack">
            <div className="stats">
              <div><strong style={{ fontSize: 22 }}>{stats.views_30}</strong><div className="muted">Views, last 30 days</div></div>
              <div><strong style={{ fontSize: 22 }}>{stats.viewers_30}</strong><div className="muted">People, last 30 days</div></div>
              <div><strong style={{ fontSize: 22 }}>{stats.viewers_all}</strong><div className="muted">People ever ({stats.views_all} views)</div></div>
            </div>
            <DayBars days={stats.days} />
            {stats.can_see_people ? (
              <section>
                <h3>Who viewed</h3>
                {stats.people.length === 0 ? <p className="muted">Nobody has opened this page yet.</p> : (
                  <ul className={d.versionList}>
                    {stats.people.map((p) => (
                      <li key={p.user_id}>
                        <div className={d.nameStack}><span>{people.get(p.user_id) || 'A former member'}</span>
                          <span className="muted">First {formatDate(p.first_viewed_at)} · {p.views} {p.views === 1 ? 'view' : 'views'}</span></div>
                        <span className="muted">{ago(p.last_viewed_at)}</span>
                      </li>
                    ))}
                  </ul>
                )}
              </section>
            ) : <p className="muted">Only people who can edit pages see who viewed.</p>}
          </div>
        )}
      </Drawer>
    </>
  );
}

export function KbInsightsPanel({ onGo }: { onGo: (id: string) => void }) {
  const [data, setData] = useState<Insights | null>(null);
  const [error, setError] = useState('');
  useEffect(() => { rpc<Insights>('docs', 'kb_insights', { p_limit: 8 }).then(setData).catch((err) => setError(friendly(err))); }, []);
  if (error === NOT_READY) return null;
  if (error) return <p className="muted">{error}</p>;
  if (!data) return null;
  return (
    <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(260px, 1fr))', gap: 12 }}>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>Popular pages <span className="muted">· last 30 days</span></h3>
        {data.popular.length === 0 ? <p className="muted">No views in the last 30 days yet.</p> : (
          <ol className={d.versionList}>
            {data.popular.map((p) => (
              <li key={p.id}>
                <span aria-hidden="true">{p.icon || <DocsIcon name="file" size={16} />}</span>
                <button type="button" className={d.nameButton} onClick={() => onGo(p.id)}>{p.title}</button>
                <span className="muted">{p.views} views · {p.viewers} {p.viewers === 1 ? 'person' : 'people'}</span>
              </li>
            ))}
          </ol>
        )}
      </section>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>Nobody has read in 90 days <span className="muted">· {data.unread_count}</span></h3>
        {data.unread.length === 0 ? <p className="muted">Every page was read in the last 90 days.</p> : (
          <ul className={d.versionList}>
            {data.unread.slice(0, 8).map((p) => (
              <li key={p.id}>
                <span aria-hidden="true">{p.icon || <DocsIcon name="file" size={16} />}</span>
                <button type="button" className={d.nameButton} onClick={() => onGo(p.id)}>{p.title}</button>
                <span className="muted">{p.last_viewed_at ? `Last read ${formatDate(p.last_viewed_at)}` : 'Never opened'}</span>
              </li>
            ))}
          </ul>
        )}
      </section>
    </div>
  );
}

// ---------- search filters ----------

export type SearchFilters = { space: string; label: string; author: string; since: string };
export const NO_FILTERS: SearchFilters = { space: '', label: '', author: '', since: '' };
export const hasFilters = (f: SearchFilters) => !!(f.space || f.label || f.author || f.since);

const SINCE: [string, string][] = [['', 'Any time'], ['7', 'Last 7 days'], ['30', 'Last 30 days'], ['90', 'Last 90 days'], ['365', 'Last year']];

export function searchFiltered(words: string, f: SearchFilters) {
  const since = f.since ? new Date(Date.now() - Number(f.since) * 86400000).toISOString().slice(0, 10) : null;
  return rpc<any[]>('docs', 'kb_search_filtered', {
    p_query: words, p_space: f.space || null, p_label: f.label || null, p_author: f.author || null, p_updated_after: since, p_limit: 30
  }).catch((err) => { throw new Error(friendly(err)); });
}

export function SearchFilterBar({ value, onChange, spaces, people }: {
  value: SearchFilters; onChange: (f: SearchFilters) => void; spaces: Space[]; people: Map<string, string>;
}) {
  const [open, setOpen] = useState(hasFilters(value));
  const [labels, setLabels] = useState<string[]>([]);
  useEffect(() => {
    if (!open) return;
    rpc<any[]>('docs', 'kb_labels_list').then((l) => setLabels((l || []).map((x: any) => (typeof x === 'string' ? x : x.label)).filter(Boolean))).catch(() => setLabels([]));
  }, [open]);
  const set = (patch: Partial<SearchFilters>) => onChange({ ...value, ...patch });
  if (!open) return <button type="button" className="small" onClick={() => setOpen(true)}>Filters</button>;
  return (
    <div className="stack" style={{ gap: 6 }} aria-label="Search filters">
      {spaces.length > 0 && (
        <select aria-label="Space" value={value.space} onChange={(e) => set({ space: e.target.value })}>
          <option value="">Any space</option>
          {spaces.map((s) => <option key={s.id} value={s.id}>{s.icon} {s.name}</option>)}
        </select>
      )}
      <select aria-label="Label" value={value.label} onChange={(e) => set({ label: e.target.value })}>
        <option value="">Any label</option>
        {labels.map((l) => <option key={l} value={l}>{l}</option>)}
      </select>
      <select aria-label="Written or edited by" value={value.author} onChange={(e) => set({ author: e.target.value })}>
        <option value="">Anyone</option>
        {Array.from(people.entries()).map(([id, name]) => <option key={id} value={id}>{name}</option>)}
      </select>
      <select aria-label="Last updated" value={value.since} onChange={(e) => set({ since: e.target.value })}>
        {SINCE.map(([v, label]) => <option key={v} value={v}>{label}</option>)}
      </select>
      <button type="button" className="small" onClick={() => { onChange(NO_FILTERS); setOpen(false); }}>Clear filters</button>
    </div>
  );
}
