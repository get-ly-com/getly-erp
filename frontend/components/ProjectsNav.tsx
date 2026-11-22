import Link from 'next/link';
import { useRouter } from 'next/router';

export const SECTIONS = [
  { name: 'Projects', path: '/saas/projects' },
  { name: 'My tasks', path: '/saas/projects/my-tasks' },
  { name: 'Timesheet', path: '/saas/projects/timesheet' },
  { name: 'Workload', path: '/saas/projects/workload' },
  { name: 'Approvals', path: '/saas/projects/approvals' },
  { name: 'Contracts', path: '/saas/projects/contracts' },
  { name: 'Change orders', path: '/saas/projects/change-orders' },
  { name: 'RFIs & snags', path: '/saas/projects/site-issues' },
  { name: 'Submittals', path: '/saas/projects/submittals' },
  { name: 'Drawings', path: '/saas/projects/drawings' },
  { name: 'Inspections', path: '/saas/projects/inspections' },
  { name: 'Meetings', path: '/saas/projects/meetings' },
  { name: 'Templates', path: '/saas/projects/templates' },
  { name: 'Automations', path: '/saas/projects/automations' },
  { name: 'Job cost', path: '/saas/projects/job-cost' },
  { name: 'Legal', path: '/saas/projects/legal' },
  { name: 'Farm', path: '/saas/projects/farm' },
  { name: 'Fishing', path: '/saas/projects/fishing' },
  { name: 'Media', path: '/saas/projects/media' }
];

export default function ProjectsNav() {
  const { pathname } = useRouter();
  // A project's own page belongs to the list
  const current = pathname === '/saas/projects/[id]' ? '/saas/projects' : pathname;
  return (
    <nav className="subnav">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''}>{name}</Link>
      ))}
    </nav>
  );
}
