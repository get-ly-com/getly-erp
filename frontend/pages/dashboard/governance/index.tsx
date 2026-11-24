import Link from 'next/link';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { Bars, Card, GovPage, Loading, Meter, Pill, SEVERITY, Stat, co2, day, dueText, monthName, num, useRpc, when } from '@/components/GovKit';
import g from '@/styles/governance.module.css';

export default function GovernanceHome() {
  return <AppShell><Overview /></AppShell>;
}

type Home = {
  base: string;
  frameworks: { id: string; name: string; pct: number; met: number; applicable: number; partial: number; gaps: number }[];
  controls: { total: number; effective: number; failing: number; attention: number };
  failing: { id: string; ref: number; title: string; summary: string | null }[];
  findings: { id: string; audit_id: string; title: string; severity: string; status: string; due_on: string | null; owner: string | null }[];
  requests: { open: number; late: number; waiting: number };
  audits: { id: string; title: string; status: string; kind: string; ends_on: string | null }[];
  meetings: { id: string; title: string; board: string; starts_at: string; location: string }[];
  dates: { id: string; title: string; entity: string | null; due_on: string; kind: string }[];
  policies: { published: number; review_due: number; mine: number };
  emissions: { year: number; s1: number; s2: number; s3: number; total: number; same_time_last_year: number; revenue: number; months: { month: string; kg: number }[] };
  entities: number;
};

const TITLE = 'Governance';
const LINE = 'How ready you are for each framework, what auditors still need, what the board has coming up, and your carbon footprint this year.';

function Overview() {
  const { data, error, reload } = useRpc<Home>('home');
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const e = data.emissions;
  const change = e.same_time_last_year > 0 ? ((e.total - e.same_time_last_year) / e.same_time_last_year) * 100 : null;
  const intensity = e.revenue > 0 ? e.total / (e.revenue / 1000) : null;
  const avg = data.frameworks.length ? Math.round(data.frameworks.reduce((a, f) => a + f.pct, 0) / data.frameworks.length) : 0;
  const nextMeeting = data.meetings[0];
  const lateDates = data.dates.filter((d) => d.due_on < new Date().toISOString().slice(0, 10)).length;

  return (
    <GovPage title={TITLE} line={LINE}>
      <div className="stats">
        <Stat label="Readiness" value={data.frameworks.length ? `${avg}%` : '-'} tone={data.frameworks.length ? (avg >= 80 ? 'good' : avg >= 50 ? 'warn' : 'bad') : undefined}
          note={data.frameworks.length ? `Average of ${data.frameworks.length} ${data.frameworks.length === 1 ? 'framework' : 'frameworks'}` : 'No frameworks yet'} href="/dashboard/governance/compliance" />
        <Stat label="Open findings" value={data.findings.length} tone={data.findings.some((f) => ['high', 'critical'].includes(f.severity)) ? 'bad' : data.findings.length ? 'warn' : 'good'}
          note={data.findings.length ? `${data.findings.filter((f) => ['high', 'critical'].includes(f.severity)).length} high or critical` : 'Nothing open'} href="/dashboard/governance/audits" />
        <Stat label="Next board date" value={nextMeeting ? day(nextMeeting.starts_at) : '-'} note={nextMeeting ? nextMeeting.title : 'Nothing scheduled'} href="/dashboard/governance/board" />
        <Stat label={`Emissions ${e.year} so far`} value={co2(e.total)}
          tone={change === null ? undefined : change > 0 ? 'bad' : 'good'}
          note={change === null ? 'Nothing to compare with yet' : `${change > 0 ? 'Up' : 'Down'} ${Math.abs(change).toFixed(0)}% on the same months last year`} href="/dashboard/governance/carbon" />
      </div>

      <div className={g.grid2}>
        <Card title="Readiness by framework" aside={<Link href="/dashboard/governance/compliance">Open</Link>}>
          {data.frameworks.length === 0
            ? <EmptyState compact icon="check" title="No frameworks yet" line="Add SOC 2, ISO 27001 or the privacy basics to see how ready you are." action={{ label: 'Add a framework', href: '/dashboard/governance/compliance' }} />
            : (
              <div className="stack">
                {data.frameworks.map((f) => (
                  <div key={f.id} className={g.framework}>
                    <div className={g.frameworkHead}><strong>{f.name}</strong><span className={g.big} style={{ fontSize: 'var(--text-xl)' }}>{f.pct}%</span></div>
                    <Meter pct={f.pct} label={`${f.name} readiness`} />
                    <div className={g.split}><span><b>{f.met}</b> of {f.applicable} in good order</span><span><b>{f.partial}</b> need work</span><span><b>{f.gaps}</b> with no control</span></div>
                  </div>
                ))}
              </div>
            )}
        </Card>

        <Card title="Needs attention" aside={`${data.controls.effective} of ${data.controls.total} controls working`}>
          {data.failing.length === 0 && data.findings.length === 0 && data.requests.late === 0 && lateDates === 0
            ? <EmptyState compact tone="done" icon="check" title="All clear" line="No failing controls, open findings or late dates." />
            : (
              <ul className={g.list}>
                {data.failing.map((c) => (
                  <li key={c.id}>
                    <div className={g.grow}><Link href={`/dashboard/governance/controls?id=${c.id}`}>{c.title}</Link>{c.summary && <span className="muted small">{c.summary}</span>}</div>
                    <Pill tone="bad">Failing</Pill>
                  </li>
                ))}
                {data.findings.slice(0, 4).map((f) => (
                  <li key={f.id}>
                    <div className={g.grow}><Link href={`/dashboard/governance/audits?id=${f.audit_id}`}>{f.title}</Link><span className="muted small">Finding · {f.owner || 'No owner'} · {dueText(f.due_on)}</span></div>
                    <Pill tone={SEVERITY[f.severity].tone}>{SEVERITY[f.severity].label}</Pill>
                  </li>
                ))}
                {data.requests.late > 0 && (
                  <li>
                    <div className={g.grow}><Link href="/dashboard/governance/audits">Audit requests past their date</Link><span className="muted small">{data.requests.open} open, {data.requests.waiting} with the auditor</span></div>
                    <Pill tone="bad">{data.requests.late} late</Pill>
                  </li>
                )}
              </ul>
            )}
        </Card>
      </div>

      <div className={g.grid2}>
        <Card title="Board and key dates" aside={<Link href="/dashboard/governance/dates">All dates</Link>}>
          {data.meetings.length === 0 && data.dates.length === 0
            ? <EmptyState compact icon="clock" title="Nothing coming up" line="Board meetings and filing dates for the next 90 days show here." action={{ label: 'Add a key date', href: '/dashboard/governance/dates?new=1' }} />
            : (
              <ul className={g.list}>
                {data.meetings.map((m) => (
                  <li key={m.id}>
                    <div className={g.grow}><Link href={`/dashboard/governance/board?meeting=${m.id}`}>{m.title}</Link><span className="muted small">{m.board}{m.location ? ` · ${m.location}` : ''}</span></div>
                    <span className="chip">{when(m.starts_at)}</span>
                  </li>
                ))}
                {data.dates.map((d) => {
                  const late = d.due_on < new Date().toISOString().slice(0, 10);
                  return (
                    <li key={d.id}>
                      <div className={g.grow}><Link href="/dashboard/governance/dates">{d.title}</Link><span className="muted small">{d.entity || 'All companies'} · due {day(d.due_on)}</span></div>
                      <Pill tone={late ? 'bad' : 'warn'}>{dueText(d.due_on)}</Pill>
                    </li>
                  );
                })}
              </ul>
            )}
        </Card>

        <Card title={`Emissions in ${e.year}`} aside={<Link href="/dashboard/governance/carbon">Open</Link>}>
          <div className={g.scopes}>
            <div className={g.scope}><span className="muted small">Scope 1, fuel</span><strong>{co2(e.s1)}</strong></div>
            <div className={g.scope}><span className="muted small">Scope 2, electricity</span><strong>{co2(e.s2)}</strong></div>
            <div className={g.scope}><span className="muted small">Scope 3, purchases</span><strong>{co2(e.s3)}</strong></div>
          </div>
          <Bars rows={e.months.map((m) => ({ label: monthName(m.month), parts: [Number(m.kg)] }))} series={['CO2e']} format={(v) => co2(v)} />
          <p className="muted small">{intensity !== null ? `${num(intensity)} kg CO2e for every ${data.base} 1,000 of sales.` : 'Intensity shows once there are sales this year.'}</p>
        </Card>
      </div>

      <div className={g.grid3}>
        <Stat label="Policies published" value={data.policies.published} note={data.policies.mine ? `${data.policies.mine} waiting for you to read and sign` : data.policies.review_due ? `${data.policies.review_due} due for review` : 'All signed by you'} href="/dashboard/governance/policies" />
        <Stat label="Audits in progress" value={data.audits.length} note={data.audits[0] ? `${data.audits[0].title}` : 'None running'} href="/dashboard/governance/audits" />
        <Stat label="Companies in the register" value={data.entities} note="Directors, shareholders and filings" href="/dashboard/governance/entities" />
      </div>
    </GovPage>
  );
}
