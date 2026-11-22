import Link from 'next/link';
import { useRouter } from 'next/router';
import navStyles from '@/styles/school.module.css';

export const SECTIONS = [
  { name: 'Classes', path: '/saas/school' },
  { name: 'Attendance', path: '/saas/school/attendance' },
  { name: 'Timetable', path: '/saas/school/timetable' },
  { name: 'Lesson plans', path: '/saas/school/lessons' },
  { name: 'Cover', path: '/saas/school/cover' },
  { name: 'Exams', path: '/saas/school/exams' },
  { name: 'Seating', path: '/saas/school/seating' },
  { name: 'Report cards', path: '/saas/school/report-cards' },
  { name: 'Transcripts', path: '/saas/school/transcript' },
  { name: 'Homework', path: '/saas/school/homework' },
  { name: 'Library', path: '/saas/school/library' },
  { name: 'Behaviour', path: '/saas/school/behaviour' },
  { name: 'Health', path: '/saas/school/health' },
  { name: 'Fees', path: '/saas/school/fees' },
  { name: 'Transport', path: '/saas/school/transport' },
  { name: 'Parents', path: '/saas/school/parents' },
  { name: 'Messages', path: '/saas/school/messages' },
  { name: 'Admissions', path: '/saas/school/admissions' },
  { name: 'End of year', path: '/saas/school/promotion' },
  { name: 'Teachers and HR', path: '/saas/school/teachers' }
];

export type Overview = {
  can_admin: boolean;
  classes: { id: string; name: string; section: string | null; year_label: string | null; teacher: string | null; is_active: boolean; students: number; marked_today: number; present_today: number }[];
  terms: { id: string; name: string; starts_on: string | null; ends_on: string | null }[];
  subjects: { id: string; name: string; max_marks: number }[];
};

export const className = (c: { name: string; section?: string | null }) => c.section ? `${c.name} ${c.section}` : c.name;

export default function SchoolNav() {
  const { pathname } = useRouter();
  // A class's own page belongs to Classes, a printed card to Report cards
  const current = pathname.startsWith('/saas/school/class') ? '/saas/school'
    : pathname.startsWith('/saas/school/report-card/') ? '/saas/school/report-cards'
    : pathname.startsWith('/saas/school/exam-card/') ? '/saas/school/exams' : pathname;
  return (
    <nav className={`subnav no-print ${navStyles.nav}`} aria-label="School">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
