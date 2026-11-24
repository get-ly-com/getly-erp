import Link from 'next/link';
import { useRouter } from 'next/router';
import navStyles from '@/styles/school.module.css';

export const SECTIONS = [
  { name: 'Classes', path: '/dashboard/school' },
  { name: 'Attendance', path: '/dashboard/school/attendance' },
  { name: 'Timetable', path: '/dashboard/school/timetable' },
  { name: 'Lesson plans', path: '/dashboard/school/lessons' },
  { name: 'Cover', path: '/dashboard/school/cover' },
  { name: 'Exams', path: '/dashboard/school/exams' },
  { name: 'Seating', path: '/dashboard/school/seating' },
  { name: 'Report cards', path: '/dashboard/school/report-cards' },
  { name: 'Transcripts', path: '/dashboard/school/transcript' },
  { name: 'Homework', path: '/dashboard/school/homework' },
  { name: 'Library', path: '/dashboard/school/library' },
  { name: 'Behaviour', path: '/dashboard/school/behaviour' },
  { name: 'Health', path: '/dashboard/school/health' },
  { name: 'Fees', path: '/dashboard/school/fees' },
  { name: 'Transport', path: '/dashboard/school/transport' },
  { name: 'Parents', path: '/dashboard/school/parents' },
  { name: 'Messages', path: '/dashboard/school/messages' },
  { name: 'Admissions', path: '/dashboard/school/admissions' },
  { name: 'End of year', path: '/dashboard/school/promotion' },
  { name: 'Teachers and HR', path: '/dashboard/school/teachers' }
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
  const current = pathname.startsWith('/dashboard/school/class') ? '/dashboard/school'
    : pathname.startsWith('/dashboard/school/report-card/') ? '/dashboard/school/report-cards'
    : pathname.startsWith('/dashboard/school/exam-card/') ? '/dashboard/school/exams' : pathname;
  return (
    <nav className={`subnav no-print ${navStyles.nav}`} aria-label="School">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={current === path ? 'active' : ''} aria-current={current === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}
