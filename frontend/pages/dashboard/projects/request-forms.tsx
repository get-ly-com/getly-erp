import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ProjectRequestForms from '@/components/ProjectRequestForms';
import ProjectsNav from '@/components/ProjectsNav';
import { api } from '@/lib/api';

export default function RequestFormsPage() {
  return <AppShell><RequestForms /></AppShell>;
}

function RequestForms() {
  const router = useRouter();
  const projectId = typeof router.query.project === 'string' ? router.query.project : '';
  const [projects, setProjects] = useState<any[]>([]);
  const [detail, setDetail] = useState<any>(null);
  const [people, setPeople] = useState<any[]>([]);
  useEffect(() => {
    api.get('/api/projects').then((l) => setProjects(Array.isArray(l) ? l : [])).catch(() => undefined);
    api.get('/api/projects/people').then((l) => setPeople(Array.isArray(l) ? l : [])).catch(() => undefined);
  }, []);
  useEffect(() => {
    setDetail(null);
    if (projectId) api.get(`/api/projects/${projectId}`).then(setDetail).catch(() => setDetail(null));
  }, [projectId]);
  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head"><div><h1>Request forms</h1><p className="muted">Let your team, or anyone with a link, send requests that become tasks on a project.</p></div></div>
      <label>Project
        <select value={projectId} onChange={(e) => router.replace({ query: e.target.value ? { project: e.target.value } : {} })}>
          <option value="">Choose a project</option>{projects.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
        </select>
      </label>
      {!projectId ? <div className="card"><EmptyState icon="search" title="Choose a project" line="Forms belong to one project." /></div>
        : <ProjectRequestForms projectId={projectId} stages={detail?.stages || []} people={people} />}
    </div>
  );
}
