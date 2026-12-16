import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { api } from '@/lib/api';

// Project chooser shared by the planning screens (WBS, Schedule, Baselines). The choice lives in ?project= so a link
// opens the same project; the first open project is picked when none is given.
type Project = { id: string; number: string; name: string; status: string };

export function useProjectChoice() {
  const router = useRouter();
  const [projects, setProjects] = useState<Project[] | null>(null);
  const [error, setError] = useState('');
  const chosen = typeof router.query.project === 'string' ? router.query.project : '';

  useEffect(() => {
    api.get('/api/projects')
      .then((list: Project[]) => setProjects(list.filter((row) => !['done', 'cancelled'].includes(row.status))))
      .catch((err: any) => { setError(err.message); setProjects([]); });
  }, []);

  useEffect(() => {
    if (!router.isReady || chosen || !projects || projects.length === 0) return;
    router.replace({ pathname: router.pathname, query: { ...router.query, project: projects[0].id } }, undefined, { shallow: true });
  }, [router.isReady, chosen, projects]);

  const choose = (id: string) => router.replace({ pathname: router.pathname, query: { ...router.query, project: id } }, undefined, { shallow: true });
  return { projects, projectId: chosen, choose, error };
}

export default function ProjectPlanPicker({ projects, value, onChange }: { projects: Project[]; value: string; onChange: (id: string) => void }) {
  return (
    <label className="field" style={{ minWidth: 240 }}>
      <span className="sr-only">Project</span>
      <select value={value} onChange={(event) => onChange(event.target.value)} aria-label="Project">
        {projects.map((p) => <option key={p.id} value={p.id}>{p.number ? `${p.number} · ` : ''}{p.name}</option>)}
      </select>
    </label>
  );
}
