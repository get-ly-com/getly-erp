import Head from 'next/head';
import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { INCIDENT_IMPACT, INCIDENT_STATUS, Incident, StatusComponent, StatusPublic, statusApi } from '@/lib/help';
import s from '@/styles/status.module.css';

// Public status page (migration 892). Everything here is measured: the results of the checks the database runs every
// 5 minutes, and incidents posted by ErpJoy staff. Like /trust, it makes no uptime promise. A day with no checks shows
// as "no data", never as up, and the uptime figure is only ever passed checks divided by all checks.
const REFRESH_MS = 60_000;

const STATE_LABEL: Record<string, string> = { up: 'Passing', down: 'Failing', unknown: 'No recent check' };

const pct = (up: number, total: number) => {
  const value = (up / total) * 100;
  return value === 100 ? '100' : value >= 99.99 ? '99.99' : value.toFixed(2);
};
const dayLabel = (iso: string) => new Date(`${iso}T00:00:00Z`).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC' });
const when = (iso: string) => new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
const ago = (iso: string) => {
  const minutes = Math.max(0, Math.round((Date.now() - new Date(iso).getTime()) / 60000));
  if (minutes < 1) return 'just now';
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.round(minutes / 60);
  return hours < 48 ? `${hours} h ago` : `${Math.round(hours / 24)} days ago`;
};

function dayTone(up: number, total: number) {
  if (!total) return s.none;
  if (up === total) return s.ok;
  return up / total >= 0.95 ? s.partial : s.bad;
}

function Bars({ c }: { c: StatusComponent }) {
  return (
    <div className={s.bars} role="img" aria-label={`${c.name}, daily check results for the last 90 days`}>
      {c.days.map(([day, up, total]) => (
        <span key={day} className={`${s.bar} ${dayTone(up, total)}`}
          title={total ? `${dayLabel(day)}: ${up} of ${total} checks passed (${pct(up, total)}%)` : `${dayLabel(day)}: no data`} />
      ))}
    </div>
  );
}

// Share of checks that passed over the last N days, from the same daily counts the bars use. Today counts as day 1.
function windowPct(c: StatusComponent, days: number) {
  let up = 0;
  let total = 0;
  c.days.slice(-days).forEach(([, u, t]) => { up += u; total += t; });
  return total ? `${pct(up, total)}%` : 'no data';
}

function Availability({ c }: { c: StatusComponent }) {
  return (
    <p className={`${s.muted} ${s.small}`} style={{ margin: '4px 0 0' }}>
      Checks passed: {[7, 30, 90].map((d) => `${d} days ${windowPct(c, d)}`).join(' · ')}
    </p>
  );
}

function IncidentCard({ i, names }: { i: Incident; names: Record<string, string> }) {
  return (
    <article className={`${s.incident} ${i.status === 'resolved' ? '' : s[`impact_${i.impact}`] || ''}`}>
      <header>
        <h3>{i.title}</h3>
        <span className={s.tag}>{i.status === 'resolved' ? 'Resolved' : `${INCIDENT_IMPACT[i.impact]} · ${INCIDENT_STATUS[i.status]}`}</span>
      </header>
      {i.components.length > 0 && <p className={s.muted}>Affects {i.components.map((k) => names[k] || k).join(', ')}</p>}
      <ol className={s.updates}>
        {i.updates.map((u) => (
          <li key={u.id}>
            <strong>{INCIDENT_STATUS[u.status as Incident['status']] || u.status}</strong>
            <span className={s.muted}> · {when(u.at)}</span>
            <p>{u.body}</p>
          </li>
        ))}
      </ol>
      <p className={s.muted}>Started {when(i.started_at)}{i.resolved_at ? `, resolved ${when(i.resolved_at)}` : ''}</p>
    </article>
  );
}

export default function Status() {
  const [data, setData] = useState<StatusPublic | null>(null);
  const [error, setError] = useState(false);

  const load = useCallback(() => statusApi.public().then((d) => { setData(d); setError(false); }).catch(() => setError(true)), []);
  useEffect(() => {
    load();
    const timer = setInterval(load, REFRESH_MS);
    return () => clearInterval(timer);
  }, [load]);

  const names: Record<string, string> = {};
  data?.components.forEach((c) => { names[c.key] = c.name; });

  let banner = { tone: s.none, title: 'Loading the latest checks', line: '' };
  if (error && !data) banner = { tone: s.bad, title: 'The status page could not load its data', line: 'That may itself mean something is wrong. Please try again in a minute.' };
  else if (data) {
    const open = data.open_incidents;
    const down = data.components.filter((c) => c.state === 'down');
    const unknown = data.components.filter((c) => c.state === 'unknown');
    if (open.length) {
      const worst = open.some((i) => i.impact === 'critical') ? 'critical' : open.some((i) => i.impact === 'major') ? 'major' : open[0].impact;
      banner = { tone: worst === 'maintenance' ? s.info : worst === 'minor' ? s.partial : s.bad, title: open.length === 1 ? open[0].title : `${open.length} open incidents`, line: 'See the updates below.' };
    } else if (!data.measured_since) {
      banner = { tone: s.none, title: 'Checks have just started', line: 'Results appear here within a few minutes.' };
    } else if (down.length) {
      banner = { tone: s.bad, title: `${down.map((c) => c.name).join(', ')} failed the latest check`, line: 'We check again every 5 minutes.' };
    } else if (unknown.length === data.components.length) {
      banner = { tone: s.none, title: 'No recent check results', line: 'The checks have not reported in the last 15 minutes, so we cannot say how things are right now.' };
    } else {
      banner = { tone: s.ok, title: unknown.length ? 'The latest checks are passing' : 'All checks are passing', line: unknown.length ? `No recent result for ${unknown.map((c) => c.name).join(', ')}.` : '' };
    }
  }

  return (
    <div className={s.page}>
      <Head>
        <title>ErpJoy status</title>
        <meta name="description" content="Live check results for the ErpJoy app, API, database, email and card payments, and any incidents." />
      </Head>
      <header className={s.top}>
        <Link href="/" className={s.brand}>ErpJoy</Link>
        <span className={s.muted}>System status</span>
      </header>
      <main className={s.main}>
        <h1>System status</h1>
        <div className={`${s.banner} ${banner.tone}`} role="status" aria-live="polite">
          <strong>{banner.title}</strong>
          {banner.line && <span>{banner.line}</span>}
        </div>

        {data && data.open_incidents.length > 0 && (
          <section aria-labelledby="open">
            <h2 id="open">Current incidents</h2>
            {data.open_incidents.map((i) => <IncidentCard key={i.id} i={i} names={names} />)}
          </section>
        )}

        <section aria-labelledby="components">
          <h2 id="components">Components</h2>
          {!data ? (
            <div className={s.placeholder} aria-hidden="true" />
          ) : data.components.map((c) => (
            <div key={c.key} className={s.component}>
              <div className={s.row}>
                <div>
                  <h3>{c.name}</h3>
                  <p className={s.muted}>{c.what_we_check}</p>
                </div>
                <span className={`${s.state} ${c.state === 'up' ? s.ok : c.state === 'down' ? s.bad : s.none}`}>{STATE_LABEL[c.state]}</span>
              </div>
              <Bars c={c} />
              <Availability c={c} />
              <div className={`${s.row} ${s.muted} ${s.small}`}>
                <span className={s.wide}>90 days ago</span>
                <span className={s.narrow}>30 days ago</span>
                <span>
                  {c.checks ? `${pct(c.up_checks, c.checks)}% of ${c.checks.toLocaleString()} checks passed` : 'No checks yet'}
                  {c.last_checked_at ? ` · last checked ${ago(c.last_checked_at)}${c.last_latency_ms != null ? `, ${c.last_latency_ms} ms` : ''}` : ''}
                </span>
                <span>Today</span>
              </div>
            </div>
          ))}
          <p className={`${s.muted} ${s.small}`}>
            <span className={`${s.key} ${s.ok}`} /> all checks passed
            <span className={`${s.key} ${s.partial}`} /> at least 95% passed
            <span className={`${s.key} ${s.bad}`} /> under 95% passed
            <span className={`${s.key} ${s.none}`} /> no data
            {' '}Days are in UTC.
          </p>
        </section>

        <section aria-labelledby="history">
          <h2 id="history">Past incidents</h2>
          {!data ? null : data.recent_incidents.length === 0 ? (
            <p className={s.muted}>No incidents resolved in the last 90 days.</p>
          ) : data.recent_incidents.map((i) => <IncidentCard key={i.id} i={i} names={names} />)}
        </section>

        <section aria-labelledby="how">
          <h2 id="how">How this page works</h2>
          <ul className={s.how}>
            <li>Every 5 minutes our database sends a check to each component and records whether it answered. The bars and percentages above are those results, nothing more.</li>
            <li>A check that gets no answer within 3 minutes counts as failed. A day with no checks at all shows as no data, not as up.</li>
            <li>{data?.measured_since ? `Checks started on ${dayLabel(data.measured_since.slice(0, 10))}, so days before that have no data.` : 'Checks have only just started.'}</li>
            <li>Email and card payment checks only show that the provider we use answers. They cannot prove that a given email or payment went through.</li>
            <li>The 7, 30 and 90 day figures are passed checks divided by all checks in those days, counting today. Days with no checks are left out, not counted as up.</li>
            <li>An incident opens by itself when a component fails 3 checks in a row, and closes by itself after 2 checks in a row pass. Our team writes the other incidents and updates. We do not promise a level of uptime.</li>
          </ul>
          {data && <p className={`${s.muted} ${s.small}`}>Updated {when(data.generated_at)}. This page refreshes every minute.</p>}
        </section>
      </main>
    </div>
  );
}
