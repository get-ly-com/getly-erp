import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SocialNav from '@/components/SocialNav';
import { PLATFORMS, PlatformMark } from '@/components/SocialForms';
import { BarChart } from '@/components/ui/DataViz';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { api, money } from '@/lib/api';
import ss from '@/styles/social.module.css';

export default function SocialResults() {
  return <AppShell><Results /></AppShell>;
}

type Row = {
  name: string;
  has_posts: boolean;
  posts: number;
  posted: number;
  leads: number;
  contacts: number;
  chats: number;
  won_deals: number;
  won_value: number;
};

const count = (n: number) => new Intl.NumberFormat().format(n || 0);
type Measure = 'leads' | 'chats' | 'won_value';

function Results() {
  const [rows, setRows] = useState<Row[] | null>(null);
  const [error, setError] = useState('');
  const [measure, setMeasure] = useState<Measure>('leads');

  const load = () => {
    setError('');
    setRows(null);
    api.get('/api/social-media/campaign-results')
      .then(setRows)
      .catch((err: any) => setError(err.message));
  };
  useEffect(load, []);

  const total = (key: keyof Row) => (rows || []).reduce((sum, row) => sum + (Number(row[key]) || 0), 0);
  const ranked = [...(rows || [])].sort((a, b) => (b.won_value - a.won_value) || (b.leads - a.leads));
  const best = ranked.find((row) => row.won_value > 0 || row.leads > 0);
  // Campaigns that went out but brought nobody in: worth a second look
  const quiet = (rows || []).filter((row) => row.posted > 0 && !row.leads && !row.chats && !row.contacts);
  const unposted = (rows || []).filter((row) => row.has_posts && row.posted < row.posts);
  const chartRows = [...(rows || [])]
    .sort((a, b) => Number(b[measure]) - Number(a[measure]))
    .slice(0, 8)
    .map((row) => ({ key: row.name.toLowerCase(), label: row.name, value: Number(row[measure]) || 0 }));

  return (
    <div className="stack">
      <SocialNav />
      <div className="page-head">
        <div>
          <h1>Results</h1>
          <p className="muted">What each campaign brought in, from posted links to leads and won deals.</p>
        </div>
      </div>
      {error && <ErrorNotice title="Campaign results didn’t load" message={error} onRetry={load} />}
      {!rows && !error && <><SkeletonStats count={4} /><SkeletonTable rows={4} columns={6} /></>}
      {rows?.length === 0 && (
        <div className="card">
          <EmptyState icon="social" title="No campaigns yet" line="Give a post a campaign name and its leads, chats and deals will add up here."
            action={{ label: 'Open the planner', href: '/dashboard/social' }} />
        </div>
      )}
      {rows && rows.length > 0 && (
        <>
          <p className={ss.headline}>
            {best
              ? <><strong>{best.name}</strong> is your best campaign: {best.won_value > 0 ? `${money(best.won_value)} won from ${count(best.won_deals)} ${best.won_deals === 1 ? 'deal' : 'deals'}` : `${count(best.leads)} ${best.leads === 1 ? 'lead' : 'leads'}`}.</>
              : <>No campaign has brought in a lead yet. Press “Post now” on a post so its link carries the campaign.</>}
          </p>
          <div className="stats">
            <Stat label="Leads" value={count(total('leads'))} note={`${count(total('contacts'))} new contacts`} />
            <Stat label="Chats" value={count(total('chats'))} />
            <Stat label="Won" value={money(total('won_value'))} note={`${count(total('won_deals'))} deals`} tone={total('won_value') > 0 ? 'good' : undefined} />
            <Stat label="Posted" value={`${count(total('posted'))} of ${count(total('posts'))}`} note={unposted.length ? `${unposted.length} ${unposted.length === 1 ? 'campaign has' : 'campaigns have'} posts not out yet` : 'Every planned post is out'}
              tone={unposted.length ? 'warn' : undefined} />
          </div>
          {quiet.length > 0 && (
            <section className={ss.attention} aria-labelledby="results-quiet">
              <h2 id="results-quiet">Worth a second look</h2>
              <ul>
                {quiet.slice(0, 4).map((row) => (
                  <li key={row.name.toLowerCase()}><span className="badge due">No response</span><strong>{row.name}</strong>
                    <span className="muted">{count(row.posted)} posted, no leads, contacts or chats yet</span></li>
                ))}
              </ul>
            </section>
          )}
          <div className="card stack">
            <h2 style={{ margin: 0 }}>Campaigns compared</h2>
            <BarChart label={`Top campaigns by ${measure === 'won_value' ? 'value won' : measure}`} rows={chartRows}
              fmt={measure === 'won_value' ? (n) => money(n) : (n) => `${count(n)} ${measure}`}
              axisFmt={measure === 'won_value' ? undefined : (n) => count(Math.round(n))}
              summary={<>Top {chartRows.length} by {measure === 'won_value' ? 'value won' : measure}. Hover or use arrow keys for each value.</>}
              toolbar={<Segmented size="sm" label="Compare by" value={measure} onChange={setMeasure}
                options={[{ value: 'leads', label: 'Leads' }, { value: 'chats', label: 'Chats' }, { value: 'won_value', label: 'Won' }]} />} />
            <div className="table-wrap">
              <table>
                <caption className="sr-only">Every campaign with its posts, leads, contacts, chats and won deals</caption>
                <thead>
                  <tr>
                    <th>Campaign</th><th className="num">Posts posted</th><th className="num">Leads</th><th className={`num ${ss.hideSm}`}>Contacts</th><th className={`num ${ss.hideSm}`}>Chats</th><th className="num">Won deals</th>
                  </tr>
                </thead>
                <tbody>
                  {ranked.map((row) => (
                    <tr key={row.name.toLowerCase()}>
                      <td>{row.name}{!row.has_posts && <div className="muted">No posts with this campaign</div>}</td>
                      <td className="num">{row.has_posts ? `${count(row.posted)} of ${count(row.posts)}` : '—'}</td>
                      <td className="num">{count(row.leads)}</td>
                      <td className={`num ${ss.hideSm}`}>{count(row.contacts)}</td>
                      <td className={`num ${ss.hideSm}`}>{count(row.chats)}</td>
                      <td className="num">{row.won_deals ? `${money(row.won_value)} (${count(row.won_deals)})` : '—'}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        </>
      )}
      <p className="muted small" style={{ margin: 0 }}>
        When you press “Post now”, the post’s link gets the campaign added, so people who fill in your web form, start a chat
        or book a meeting from it are counted here. Names match whatever the capitals.
      </p>
      <BestTimes />
    </div>
  );
}

const DAY_NAMES = ['', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const hourBlock = (hour: number) => `${String(hour).padStart(2, '0')}:00–${String(hour + 3).padStart(2, '0')}:00`;

// When the company's own posts got the most interactions (likes, comments, shares and clicks typed
// in on each posted account), in the planner's time zone
function BestTimes() {
  const [platform, setPlatform] = useState('');
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    setData(null);
    setError('');
    api.get(`/api/social-media/best-times${platform ? `?platform=${platform}` : ''}`)
      .then(setData)
      .catch((err: any) => setError(err.message));
  }, [platform, attempt]);

  const options = [{ value: '', label: 'All' }, ...Object.entries(PLATFORMS).map(([key, value]) => ({ value: key, label: value.name }))];
  const top = data?.best?.[0];

  return (
    <section className="card stack" aria-labelledby="best-times">
      <div className="page-head">
        <h2 id="best-times" style={{ margin: 0 }}>Best times to post</h2>
        <Segmented label="Platform" value={platform} onChange={setPlatform} options={options} />
      </div>
      {error && <ErrorNotice message={error} onRetry={() => setAttempt((n) => n + 1)} />}
      {!data && !error && <div style={{ display: 'grid', gap: 10 }} role="status" aria-label="Loading best times"><Skeleton width="70%" /><Skeleton height={180} radius={8} /></div>}
      {data && (
        <>
          {top && (
            <p className={ss.headline}>
              Post on <strong>{DAY_NAMES[top.weekday]}, {hourBlock(top.hour)}</strong>: {top.average} interactions a post on average.
            </p>
          )}
          <p className="muted" style={{ margin: 0 }}>
            From your posts in the last year ({data.posted} posted, {data.with_stats} with results), in {data.timezone} time.
            Open a posted post and type in its likes, comments, shares and clicks from the platform to fill this in.
          </p>
          {!data.enough && <p className="notice">Add results to at least 5 posted accounts for a reliable picture. Until then, treat this as a hint.</p>}
          {data.best.length > 1 && (
            <ol className="social-best">
              {data.best.slice(1).map((slot: any) => (
                <li key={`${slot.weekday}-${slot.hour}`}>
                  <strong>{DAY_NAMES[slot.weekday]}, {hourBlock(slot.hour)}</strong> · {slot.average} interactions a post on average ({slot.with_stats} post{slot.with_stats === 1 ? '' : 's'})
                </li>
              ))}
            </ol>
          )}
          {data.with_stats > 0 && (
            <BarChart label="Interactions a post by weekday"
              rows={data.by_weekday.map((row: any) => ({ key: String(row.weekday), label: DAY_NAMES[row.weekday].slice(0, 3), value: Number(row.average) || 0 }))}
              fmt={(n) => `${n} interactions a post`} axisFmt={(n) => count(Math.round(n))}
              summary="Average interactions a post, by weekday" />
          )}
          <div className="table-wrap">
            <table>
              <caption className="sr-only">Posts and average interactions by weekday</caption>
              <thead><tr><th>Day</th><th className="num">Posts</th><th className="num">Interactions a post</th></tr></thead>
              <tbody>
                {data.by_weekday.map((row: any) => (
                  <tr key={row.weekday}>
                    <td>{DAY_NAMES[row.weekday]}</td>
                    <td className="num">{count(row.posts)}</td>
                    <td className="num">{row.average ?? '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {data.by_platform.length > 0 && (
            <div className="table-wrap">
              <table>
                <caption className="sr-only">Results by platform</caption>
                <thead><tr><th>Platform</th><th className="num">Posted</th><th className={`num ${ss.hideSm}`}>With results</th><th className="num">Interactions a post</th><th className={`num ${ss.hideSm}`}>Views</th></tr></thead>
                <tbody>
                  {data.by_platform.map((row: any) => (
                    <tr key={row.platform}>
                      <td><span style={{ display: 'inline-flex', gap: 8, alignItems: 'center' }}><PlatformMark platform={row.platform} />{PLATFORMS[row.platform]?.name || row.platform}</span></td>
                      <td className="num">{count(row.posts)}</td>
                      <td className={`num ${ss.hideSm}`}>{count(row.with_stats)}</td>
                      <td className="num">{row.average ?? '—'}</td>
                      <td className={`num ${ss.hideSm}`}>{row.views != null ? count(row.views) : '—'}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
    </section>
  );
}
