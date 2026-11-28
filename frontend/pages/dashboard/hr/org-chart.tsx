import type React from 'react';
import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import { AgentProfile, loadAgentProfiles } from '@/components/AgentProfiles';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { PersonCell, fullName } from '@/components/HrForms';
import HrNav from '@/components/HrNav';
import Skeleton from '@/components/Skeleton';
import { api, today } from '@/lib/api';

export default function OrgChart() {
  return <AppShell><OrgChartApp /></AppShell>;
}

// Who reports to whom, from each person's manager. People who have left aren't shown;
// anyone whose manager has left sits at the top.
function OrgChartApp() {
  const [people, setPeople] = useState<any[] | null>(null);
  const [department, setDepartment] = useState('');
  const [error, setError] = useState('');
  // AI agents with a named owner, shown read-only under that person. Empty if the feature isn't there.
  const [agents, setAgents] = useState<AgentProfile[]>([]);

  const load = () => { setError(''); api.get('/api/hr/employees').then(setPeople).catch((err) => setError(err.message)); };
  useEffect(() => {
    load();
    loadAgentProfiles().then((d) => setAgents((d?.agents || []).filter((a) => a.owner_user))).catch(() => setAgents([]));
  }, []);

  const now = today();
  const current = (people || []).filter((row) => !row.end_date || row.end_date >= now);
  const ids = new Set(current.map((row) => row.id));
  const reportsOf = new Map<string, any[]>();
  for (const person of current) {
    const key = person.manager_id && ids.has(person.manager_id) ? person.manager_id : '';
    reportsOf.set(key, [...(reportsOf.get(key) || []), person]);
  }
  const departments = Array.from(new Set(current.map((row) => row.department?.name).filter(Boolean))).sort();
  const agentsOf = new Map<string, AgentProfile[]>();
  for (const agent of agents) {
    if (agent.owner_employee_id && ids.has(agent.owner_employee_id)) agentsOf.set(agent.owner_employee_id, [...(agentsOf.get(agent.owner_employee_id) || []), agent]);
  }
  const offChart = agents.filter((agent) => !agent.owner_employee_id || !ids.has(agent.owner_employee_id));
  const agentDept = (agent: AgentProfile) => agent.department || '';

  // Shows a branch if anyone in it is in the chosen department
  const inBranch = (person: any, seen: Set<string>): boolean => {
    if (seen.has(person.id)) return false;
    seen.add(person.id);
    return !department || person.department?.name === department
      || (agentsOf.get(person.id) || []).some((agent) => agentDept(agent) === department)
      || (reportsOf.get(person.id) || []).some((row) => inBranch(row, seen));
  };

  const branch = (person: any, seen: Set<string>): React.JSX.Element | null => {
    if (seen.has(person.id)) return null;
    seen.add(person.id);
    const reports = (reportsOf.get(person.id) || []).filter((row) => inBranch(row, new Set(seen)));
    const dim = department && person.department?.name !== department;
    const mine = (agentsOf.get(person.id) || []).filter((agent) => !department || agentDept(agent) === department || !dim);
    return (
      <li key={person.id}>
        <Link href={`/dashboard/hr/employee/${person.id}`} className={`org-card${dim ? ' dim' : ''}`}>
          <PersonCell person={person} name={fullName(person)} sub={person.job_title || 'No job title'} />
          {person.department && <span className="muted">{person.department.name}</span>}
          {dim && <span className="sr-only">(outside the chosen department)</span>}
          {reports.length > 0 && <span className="muted">{reports.length} {reports.length === 1 ? 'report' : 'reports'}</span>}
        </Link>
        {(reports.length > 0 || mine.length > 0) && <ul>{mine.map((agent) => agentCard(agent, fullName(person)))}{reports.map((row) => branch(row, seen))}</ul>}
      </li>
    );
  };

  // Read-only card for an AI agent, clearly marked so it is never mistaken for a person.
  const agentCard = (agent: AgentProfile, ownerName: string) => {
    const dim = department && agentDept(agent) !== department;
    return (
      <li key={`agent-${agent.agent}`}>
        <Link href={agent.family === 'brain' ? '/dashboard/brain/agents' : '/dashboard/workforce-ai'} className={`org-card${dim ? ' dim' : ''}`} style={{ borderStyle: 'dashed' }}>
          <span><span className="badge">AI agent</span> <strong>{agent.name}</strong></span>
          <span className="muted">{agent.department || 'No department'} · answers to {ownerName}</span>
        </Link>
      </li>
    );
  };

  const tops = (reportsOf.get('') || []).filter((row) => inBranch(row, new Set()));
  const seen = new Set<string>();
  const unmanaged = reportsOf.get('') || [];

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <h1>Org chart</h1>
        {departments.length > 0 && (
          <select aria-label="Department" value={department} onChange={(e) => setDepartment(e.target.value)}>
            <option value="">Everyone</option>
            {departments.map((name) => <option key={name} value={name}>{name}</option>)}
          </select>
        )}
      </div>
      {error && <ErrorNotice message={error} onRetry={() => load()} />}
      {!people ? (error ? null : <div className="card" aria-hidden="true" style={{ display: 'grid', justifyItems: 'center', gap: 16 }}><Skeleton width={220} height={56} radius={12} /><div style={{ display: 'flex', gap: 16 }}><Skeleton width={200} height={56} radius={12} /><Skeleton width={200} height={56} radius={12} /></div></div>)
        : current.length === 0 ? (
          <div className="card"><EmptyState icon="team" title="No one yet" line="Add people and set each one's manager, and the chart draws itself." action={{ label: 'Go to people', href: '/dashboard/hr' }} /></div>
        ) : (
        <div className="card org-chart-wrap">
          <ul className="org-chart" aria-label="Reporting lines">{tops.map((row) => branch(row, seen))}</ul>
        </div>
      )}
      {people && offChart.length > 0 && (
        <div className="card">
          <h3 style={{ marginTop: 0 }}>AI agents whose owner isn&apos;t on the chart</h3>
          <ul className="org-chart" aria-label="AI agents">
            {offChart.filter((agent) => !department || agentDept(agent) === department).map((agent) => agentCard(agent, agent.owner_name || agent.owner_email || 'their owner'))}
          </ul>
        </div>
      )}
      {people && current.length > 1 && unmanaged.length > 1 && (
        <p className="notice" role="status">{unmanaged.length} people have no manager set, so they sit at the top: {unmanaged.slice(0, 4).map((row) => fullName(row)).join(', ')}{unmanaged.length > 4 ? ' and more' : ''}. Open their record to set one.</p>
      )}
      <p className="muted">Set each person&apos;s manager on their record to build the chart. {current.length} people{agents.length > 0 ? `, ${agents.length} AI ${agents.length === 1 ? 'agent' : 'agents'} (marked, read-only; owners are set on the Brain agents and AI workforce pages)` : ''}.</p>
    </div>
  );
}
