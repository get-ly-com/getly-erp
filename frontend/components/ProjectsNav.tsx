import Link from 'next/link';
import { useRouter } from 'next/router';
import { useWords } from '@/components/AppShell';
import { pluralize } from '@/lib/industry';

export const SECTIONS = [
  { name: 'Projects', path: '/dashboard/projects' }, // label is swapped for the industry's word at render time
  { name: 'Inbox', path: '/dashboard/projects/inbox' },
  { name: 'My tasks', path: '/dashboard/projects/my-tasks' },
  { name: 'Timesheet', path: '/dashboard/projects/timesheet' },
  { name: 'Fill my timesheet', path: '/dashboard/projects/time-suggestions' },
  { name: 'Time insights', path: '/dashboard/projects/time-insights' },
  { name: 'Workload', path: '/dashboard/projects/workload' },
  { name: 'Sprints', path: '/dashboard/projects/sprints' },
  { name: 'Goals', path: '/dashboard/projects/goals' },
  { name: 'Request forms', path: '/dashboard/projects/request-forms' },
  { name: 'Resource plan', path: '/dashboard/projects/resource-plan' },
  { name: 'Find the right person', path: '/dashboard/projects/resource-match' },
  { name: 'Skills', path: '/dashboard/projects/resource-skills' },
  { name: 'Portfolio', path: '/dashboard/projects/portfolio' },
  { name: 'Approvals', path: '/dashboard/projects/approvals' },
  { name: 'Contracts', path: '/dashboard/projects/contracts' },
  { name: 'Change orders', path: '/dashboard/projects/change-orders' },
  { name: 'RFIs & snags', path: '/dashboard/projects/site-issues' },
  { name: 'Submittals', path: '/dashboard/projects/submittals' },
  { name: 'Drawings', path: '/dashboard/projects/drawings' },
  { name: 'Inspections', path: '/dashboard/projects/inspections' },
  { name: 'Meetings', path: '/dashboard/projects/meetings' },
  { name: 'Work breakdown', path: '/dashboard/projects/wbs' },
  { name: 'Schedule', path: '/dashboard/projects/schedule' },
  { name: 'Baselines', path: '/dashboard/projects/baselines' },
  { name: 'Health', path: '/dashboard/projects/health' },
  { name: 'Templates', path: '/dashboard/projects/templates' },
  { name: 'Automations', path: '/dashboard/projects/automations' },
  { name: 'Job cost', path: '/dashboard/projects/job-cost' },
  { name: 'Legal', path: '/dashboard/projects/legal' },
  { name: 'Farm', path: '/dashboard/projects/farm' },
  { name: 'Fishing', path: '/dashboard/projects/fishing' },
  { name: 'Media', path: '/dashboard/projects/media' }
];

export default function ProjectsNav() {
  const { pathname } = useRouter();
  const words = useWords();
  // A project's own page belongs to the list
  const current = pathname === '/dashboard/projects/[id]' ? '/dashboard/projects' : pathname;
  const label = (name: string, path: string) => (path === '/dashboard/projects' ? pluralize(words.project) : name);
  return (
    <nav className="subnav">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''}>{label(name, path)}</Link>
      ))}
    </nav>
  );
}
