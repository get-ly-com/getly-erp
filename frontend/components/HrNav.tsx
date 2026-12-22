import Link from 'next/link';
import { useRouter } from 'next/router';
import navStyles from '@/styles/hr.module.css';

export const SECTIONS = [
  { name: 'People', path: '/dashboard/hr' },
  { name: 'Org chart', path: '/dashboard/hr/org-chart' },
  { name: 'Reorg planning', path: '/dashboard/hr/reorg' },
  { name: 'Leave', path: '/dashboard/hr/leave' },
  { name: 'Leave policies', path: '/dashboard/hr/leave-policies' },
  { name: 'Team calendar', path: '/dashboard/hr/calendar' },
  { name: 'Leave in hours and pay', path: '/dashboard/hr/leave-hours-pay' },
  { name: 'Attendance', path: '/dashboard/hr/attendance' },
  { name: 'QR attendance', path: '/dashboard/hr/qr-attendance' },
  { name: 'Scan in or out', path: '/dashboard/hr/scan' },
  { name: 'Overtime', path: '/dashboard/hr/overtime' },
  { name: 'Rota', path: '/dashboard/hr/rota' },
  { name: 'Rooms and desks', path: '/dashboard/hr/spaces' },
  { name: 'Visitors', path: '/dashboard/hr/visitors' },
  { name: 'Equipment', path: '/dashboard/hr/equipment' },
  { name: 'Staff requests', path: '/dashboard/hr/requests' },
  { name: 'Staff documents', path: '/dashboard/hr/documents' },
  { name: 'Staff surveys', path: '/dashboard/hr/surveys' },
  { name: 'Pulse', path: '/dashboard/hr/pulse' },
  { name: 'Guarding', path: '/dashboard/hr/security' },
  { name: 'Expenses', path: '/dashboard/hr/expenses' },
  { name: 'Benefits', path: '/dashboard/hr/benefits' },
  { name: 'Benefits checks', path: '/dashboard/hr/benefits-checks' },
  { name: 'Help me choose a benefit', path: '/dashboard/hr/benefits-advisor' },
  { name: 'Payroll', path: '/dashboard/hr/payroll' },
  { name: 'One-tap payroll', path: '/dashboard/hr/one-tap-payroll' },
  { name: 'Payroll rules', path: '/dashboard/hr/payroll-rules' },
  { name: 'Payroll outlook', path: '/dashboard/hr/payroll-outlook' },
  { name: 'Payroll audit trail', path: '/dashboard/hr/payroll-audit' },
  { name: 'Wage garnishments', path: '/dashboard/hr/garnishments' },
  { name: 'Year-end statements', path: '/dashboard/hr/year-end' },
  { name: 'Staff loans', path: '/dashboard/hr/loans' },
  { name: 'Commissions', path: '/dashboard/hr/commissions' },
  { name: 'Recruitment', path: '/dashboard/hr/recruitment' },
  { name: 'Job requisitions', path: '/dashboard/hr/requisitions' },
  { name: 'Candidate matching', path: '/dashboard/hr/recruit-match' },
  { name: 'Hiring manager review', path: '/dashboard/hr/recruitment/manager-review' },
  { name: 'Background and reference checks', path: '/dashboard/hr/recruitment/checks' },
  { name: 'Diversity in hiring', path: '/dashboard/hr/recruitment/diversity' },
  { name: 'Learning', path: '/dashboard/hr/learning' },
  { name: 'Learning paths', path: '/dashboard/hr/learning/paths' },
  { name: 'Training matrix', path: '/dashboard/hr/learning/matrix' },
  { name: 'Skills and suggestions', path: '/dashboard/hr/learning/skills' },
  { name: 'Learning analytics', path: '/dashboard/hr/learning/analytics' },
  { name: 'Training budget', path: '/dashboard/hr/learning/budget' },
  { name: 'Goals', path: '/dashboard/hr/goals' },
  { name: 'OKRs', path: '/dashboard/hr/okrs' },
  { name: 'Appraisals', path: '/dashboard/hr/appraisals' },
  { name: '360 feedback', path: '/dashboard/hr/feedback' },
  { name: 'Ongoing feedback', path: '/dashboard/hr/ongoing-feedback' },
  { name: 'My team', path: '/dashboard/hr/team' },
  { name: 'Journeys', path: '/dashboard/hr/journeys' },
  { name: '1:1 check-ins', path: '/dashboard/hr/one-to-ones' },
  { name: 'Performance insights', path: '/dashboard/hr/performance-insights' },
  { name: 'Calibration', path: '/dashboard/hr/calibration' },
  { name: 'Pay equity', path: '/dashboard/hr/pay-equity' },
  { name: 'Cases', path: '/dashboard/hr/cases' },
  { name: 'People compliance', path: '/dashboard/hr/compliance' },
  { name: 'Succession', path: '/dashboard/hr/succession' },
  { name: 'Skills', path: '/dashboard/hr/skills' },
  { name: 'Career paths', path: '/dashboard/hr/careers' },
  { name: 'Opportunities', path: '/dashboard/hr/opportunities' },
  { name: 'Internal moves', path: '/dashboard/hr/moves' },
  { name: 'Job history', path: '/dashboard/hr/job-history' },
  { name: 'Pay rounds', path: '/dashboard/hr/pay-rounds' },
  { name: 'Roles and job descriptions', path: '/dashboard/hr/roles' },
  { name: 'Positions', path: '/dashboard/hr/positions' },
  { name: 'Headcount plan', path: '/dashboard/hr/headcount-plan' },
  { name: 'Exit interviews', path: '/dashboard/hr/exit-interviews' },
  { name: 'Announcements', path: '/dashboard/hr/announcements' },
  { name: 'Kudos', path: '/dashboard/hr/kudos' },
  { name: 'People reports', path: '/dashboard/hr/reports' },
  { name: 'My details', path: '/dashboard/hr/my-details' },
  { name: 'Settings', path: '/dashboard/hr/settings' }
];

// A record's own page belongs to its section, for example a job to Recruitment
const sectionOf = (pathname: string) => {
  if (pathname === '/dashboard/hr/patrol') return '/dashboard/hr/security';
  if (['/dashboard/hr/recruitment/manager-review', '/dashboard/hr/recruitment/checks', '/dashboard/hr/recruitment/diversity'].includes(pathname)) return pathname;
  if (pathname.startsWith('/dashboard/hr/recruitment')) return '/dashboard/hr/recruitment';
  if (['/dashboard/hr/learning/paths', '/dashboard/hr/learning/matrix', '/dashboard/hr/learning/skills',
    '/dashboard/hr/learning/analytics', '/dashboard/hr/learning/budget'].includes(pathname)) return pathname;
  if (pathname.startsWith('/dashboard/hr/learning')) return '/dashboard/hr/learning';
  if (pathname.startsWith('/dashboard/hr/payroll/') || pathname.startsWith('/dashboard/hr/payslip')) return '/dashboard/hr/payroll';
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
