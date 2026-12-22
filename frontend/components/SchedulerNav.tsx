import Link from 'next/link';
import { useRouter } from 'next/router';
import s from '@/styles/scheduler.module.css';

export const SECTIONS = [
  { name: 'Bookings', path: '/dashboard/scheduler' },
  { name: 'Services', path: '/dashboard/scheduler/services' },
  { name: 'No-show guard', path: '/dashboard/scheduler/no-show-guard' },
  { name: 'Studio', path: '/dashboard/scheduler/studio' },
  { name: 'Forms', path: '/dashboard/scheduler/forms' },
  { name: 'Hotel', path: '/dashboard/scheduler/hotel' },
  { name: 'Housekeeping', path: '/dashboard/scheduler/housekeeping' },
  { name: 'Hotel chain', path: '/dashboard/scheduler/chain' },
  { name: 'Patients', path: '/dashboard/scheduler/patients' },
  { name: 'Wards', path: '/dashboard/scheduler/wards' },
  { name: 'Ward round', path: '/dashboard/scheduler/ward-round' },
  { name: 'Lab', path: '/dashboard/scheduler/lab' },
  { name: 'Follow-up', path: '/dashboard/scheduler/follow-up' },
  { name: 'Reports', path: '/dashboard/scheduler/reports' },
  { name: 'Hours', path: '/dashboard/scheduler/hours' },
  { name: 'Calendars', path: '/dashboard/scheduler/calendars' },
  { name: 'Clinical', path: '/dashboard/scheduler/clinical' },
  { name: 'Insurance', path: '/dashboard/scheduler/insurance' },
  { name: 'Funeral cases', path: '/dashboard/scheduler/funeral' },
  { name: 'Settings', path: '/dashboard/scheduler/settings' }
];

export default function SchedulerNav() {
  const { pathname: raw } = useRouter();
  // A guest folio belongs to the Hotel page
  const pathname = raw === '/dashboard/scheduler/folio' ? '/dashboard/scheduler/hotel' : raw === '/dashboard/scheduler/stay' ? '/dashboard/scheduler/wards' : raw;
  return (
    <nav className={`subnav ${s.subnav}`} aria-label="Scheduler sections">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''} aria-current={pathname === path ? 'page' : undefined}>{name}</Link>
      ))}
    </nav>
  );
}

export const LOCATIONS: Record<string, string> = { in_person: 'In person', phone: 'Phone call', video: 'Video call' };

export const WEEKDAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

// Dates here are plain YYYY-MM-DD days in the company's time zone, so the maths is done in UTC
export const addDays = (day: string, days: number) => {
  const next = new Date(`${day}T00:00:00Z`);
  next.setUTCDate(next.getUTCDate() + days);
  return next.toISOString().slice(0, 10);
};

export const weekStart = (day: string) => {
  const weekday = new Date(`${day}T00:00:00Z`).getUTCDay();
  return addDays(day, weekday === 0 ? -6 : 1 - weekday);
};

export const dayLabel = (day: string, long = false) =>
  new Date(`${day}T00:00:00Z`).toLocaleDateString(undefined, {
    timeZone: 'UTC', weekday: long ? 'long' : 'short', day: 'numeric', month: long ? 'long' : 'short'
  });

export const timeZones = (): string[] => {
  try {
    const zones = (Intl as any).supportedValuesOf('timeZone') as string[];
    return zones.includes('UTC') ? zones : ['UTC', ...zones];
  } catch {
    return ['UTC', 'Europe/London', 'Europe/Paris', 'America/New_York', 'America/Chicago', 'America/Los_Angeles', 'Asia/Karachi', 'Asia/Dubai', 'Asia/Kolkata', 'Asia/Singapore', 'Australia/Sydney'];
  }
};

// "Add to Google Calendar" needs no key: it opens Google's own new-event page filled in
const googleTime = (iso: string) => new Date(iso).toISOString().replace(/[-:]/g, '').replace(/\.\d{3}/, '');
export const googleCalendarLink = (title: string, startsAt: string, endsAt: string, details = '', location = '') => {
  const params = new URLSearchParams({ action: 'TEMPLATE', text: title, dates: `${googleTime(startsAt)}/${googleTime(endsAt)}` });
  if (details) params.set('details', details);
  if (location) params.set('location', location);
  return `https://calendar.google.com/calendar/render?${params}`;
};

export const placesText = (seatsLeft: number | null | undefined) =>
  seatsLeft === null || seatsLeft === undefined ? '' : seatsLeft === 1 ? '1 place left' : `${seatsLeft} places left`;
