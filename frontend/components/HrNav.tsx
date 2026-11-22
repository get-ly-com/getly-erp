import Link from 'next/link';
import { useRouter } from 'next/router';
import navStyles from '@/styles/hr.module.css';

export const SECTIONS = [
  { name: 'People', path: '/saas/hr' },
  { name: 'Org chart', path: '/saas/hr/org-chart' },
  { name: 'Leave', path: '/saas/hr/leave' },
  { name: 'Leave policies', path: '/saas/hr/leave-policies' },
  { name: 'Team calendar', path: '/saas/hr/calendar' },
  { name: 'Attendance', path: '/saas/hr/attendance' },
  { name: 'Overtime', path: '/saas/hr/overtime' },
  { name: 'Rota', path: '/saas/hr/rota' },
  { name: 'Rooms and desks', path: '/saas/hr/spaces' },
  { name: 'Visitors', path: '/saas/hr/visitors' },
  { name: 'Equipment', path: '/saas/hr/equipment' },
  { name: 'Staff requests', path: '/saas/hr/requests' },
  { name: 'Staff documents', path: '/saas/hr/documents' },
  { name: 'Staff surveys', path: '/saas/hr/surveys' },
  { name: 'Guarding', path: '/saas/hr/security' },
  { name: 'Expenses', path: '/saas/hr/expenses' },
  { name: 'Payroll', path: '/saas/hr/payroll' },
  { name: 'Payroll rules', path: '/saas/hr/payroll-rules' },
  { name: 'Year-end statements', path: '/saas/hr/year-end' },
  { name: 'Staff loans', path: '/saas/hr/loans' },
  { name: 'Commissions', path: '/saas/hr/commissions' },
  { name: 'Recruitment', path: '/saas/hr/recruitment' },
  { name: 'Job requisitions', path: '/saas/hr/requisitions' },
  { name: 'Learning', path: '/saas/hr/learning' },
  { name: 'Learning paths', path: '/saas/hr/learning/paths' },
  { name: 'Training matrix', path: '/saas/hr/learning/matrix' },
  { name: 'Goals', path: '/saas/hr/goals' },
  { name: 'Appraisals', path: '/saas/hr/appraisals' },
  { name: '360 feedback', path: '/saas/hr/feedback' },
  { name: '1:1 check-ins', path: '/saas/hr/one-to-ones' },
  { name: 'Cases', path: '/saas/hr/cases' },
  { name: 'People compliance', path: '/saas/hr/compliance' },
  { name: 'Succession', path: '/saas/hr/succession' },
  { name: 'Roles and job descriptions', path: '/saas/hr/roles' },
  { name: 'Exit interviews', path: '/saas/hr/exit-interviews' },
  { name: 'Announcements', path: '/saas/hr/announcements' },
  { name: 'Kudos', path: '/saas/hr/kudos' },
  { name: 'People reports', path: '/saas/hr/reports' },
  { name: 'My details', path: '/saas/hr/my-details' },
  { name: 'Settings', path: '/saas/hr/settings' }
];

// A record's own page belongs to its section, for example a job to Recruitment
const sectionOf = (pathname: string) => {
  if (pathname === '/saas/hr/patrol') return '/saas/hr/security';
  if (pathname.startsWith('/saas/hr/recruitment')) return '/saas/hr/recruitment';
  if (pathname === '/saas/hr/learning/paths' || pathname === '/saas/hr/learning/matrix') return pathname;
  if (pathname.startsWith('/saas/hr/learning')) return '/saas/hr/learning';
  if (pathname.startsWith('/saas/hr/payroll/') || pathname.startsWith('/saas/hr/payslip')) return '/saas/hr/payroll';
  return pathname;
};

export default function HrNav() {
  const { pathname } = useRouter();
  const current = sectionOf(pathname);
  return (
    <nav className={`subnav ${navStyles.nav}`} aria-label="People">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
