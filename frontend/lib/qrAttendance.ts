import { getSupabase } from './supabase';

// QR attendance (migration 8920): types and small helpers shared by the scanner, the screen and the admin pages

export type DayStatus = 'present' | 'late' | 'half_day' | 'absent' | 'leave' | 'holiday' | 'off' | 'due';
export type DayRow = {
  employee_id: string; name: string; employee_number: number; department: string | null; day: string;
  plan: 'usual' | 'rota' | 'leave' | 'holiday' | 'off'; plan_start: string | null; plan_end: string | null; plan_hours: number;
  first_in: string | null; last_out: string | null; sessions: number; is_open: boolean; open_since: string | null; hours: number;
  late_min: number; early_min: number; variance: number | null; status: DayStatus;
};
export type ScanResult = 'in' | 'out' | 'refused';
export type Device = {
  id: string; name: string; place: string | null; is_active: boolean; geofence: boolean; lat: number | null; lng: number | null; radius_m: number;
  allowed_ips: string[]; token_seconds: number; has_link: boolean; paired: boolean; online: boolean; last_seen_at: string | null; scans_7d: number;
};
export type Rules = {
  time_zone: string; start_time: string; end_time: string; break_minutes: number; work_days: number[]; late_grace: number; early_grace: number;
  late_exit_grace: number; half_day_hours: number; min_gap_seconds: number; qr_only: boolean; log_days: number; can_manage: boolean; screens: number;
};

export const STATUS: Record<DayStatus, { label: string; tone: 'good' | 'warn' | 'bad' | 'info' | 'muted' }> = {
  present: { label: 'Present', tone: 'good' }, late: { label: 'Late', tone: 'warn' }, half_day: { label: 'Half day', tone: 'warn' }, absent: { label: 'Absent', tone: 'bad' },
  leave: { label: 'On leave', tone: 'muted' }, holiday: { label: 'Public holiday', tone: 'muted' }, off: { label: 'Day off', tone: 'muted' }, due: { label: 'Not in yet', tone: 'info' }
};

const TOKEN = /^[0-9a-f]{32}$/;

// The QR code holds a link to the scanner page, so a phone's own camera app can open it too. Gives back the code, or '' for any other QR code.
export const scanLink = (origin: string, token: string) => `${origin}/dashboard/hr/scan#t=${token}`;
export const tokenFrom = (text: string): string => {
  const value = text.trim();
  if (TOKEN.test(value)) return value;
  const found = /\/dashboard\/hr\/scan#t=([0-9a-f]{32})$/.exec(value);
  return found ? found[1] : '';
};

// What to tell someone whose phone gave no location. 'blocked': it said no. 'lost': no answer yet. App versions from before the app
// could ask for location give either one, and have no location switch in the phone's settings, so the app's text covers them too.
export const placeProblem = (inApp: boolean, problem: 'blocked' | 'lost'): string => {
  if (inApp) {
    return 'The app can’t see your location, and some screens need it. In your phone’s settings, check that location is on and that this app is allowed to use it. '
      + 'If the app has no location setting there, it’s an older version: update it, or open ErpJoy in your phone’s browser to scan.';
  }
  return problem === 'blocked'
    ? 'Your phone isn’t sharing its location with ErpJoy. Some screens need it: allow location for this site in your browser settings, then check again.'
    : 'Your phone hasn’t found where you are yet, and some screens need it. Check that location is switched on, then check again.';
};

const SCREEN_KEY = /^#k=([0-9a-f]{64})$/;
export const screenLink = (origin: string, key: string) => `${origin}/attendance-screen#k=${key}`;
export const screenKeyFrom = (hash: string): string => SCREEN_KEY.exec(hash)?.[1] || '';

export const timeIn = (value: string | null | undefined, timeZone?: string) => {
  if (!value) return '—';
  try {
    return new Date(value).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit', timeZone });
  } catch {
    return new Date(value).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' });
  }
};

// 1.5 -> "+1h 30m", -0.25 -> "-0h 15m". Rounds to whole minutes first, so 0.999 is 1h and never "0h 60m".
export const varianceText = (value: number | null | undefined) => {
  if (value === null || value === undefined) return '—';
  const minutes = Math.round(Number(value) * 60);
  if (minutes === 0) return '0h';
  const size = Math.abs(minutes);
  return `${minutes > 0 ? '+' : '-'}${Math.floor(size / 60)}h${size % 60 ? ` ${String(size % 60).padStart(2, '0')}m` : ''}`;
};

// 45 min, 3 h, 3 h 47 min
export const minutesText = (minutes: number) => {
  const h = Math.floor(minutes / 60); const m = minutes % 60;
  return [h ? `${h} h` : '', m || !h ? `${m} min` : ''].filter(Boolean).join(' ');
};

// Hours are saved when someone checks out. Until then, count from when they came in.
export const hoursSoFar = (row: Pick<DayRow, 'hours' | 'open_since'>, now = Date.now()) =>
  Number(row.hours) + (row.open_since ? Math.max(0, now - Date.parse(row.open_since)) / 3600000 : 0);

// After 16 hours an open visit is a forgotten check-out, not a long shift
const LONGEST_VISIT_MS = 16 * 3600000;
export const atWork = (row: Pick<DayRow, 'is_open' | 'open_since'>, now = Date.now()) =>
  row.is_open && Boolean(row.open_since) && now - Date.parse(row.open_since!) < LONGEST_VISIT_MS;

export const reportCsv = (rows: DayRow[], timeZone: string) => [
  ['Date', 'Employee number', 'Name', 'Department', 'Status', 'Planned hours', 'First in', 'Last out', 'Sessions', 'Hours worked', 'Minutes late', 'Minutes left early', 'Variance (hours)', 'No check-out'],
  ...rows.map((r) => [r.day, r.employee_number, r.name, r.department, STATUS[r.status].label, r.plan_hours, r.first_in ? timeIn(r.first_in, timeZone) : '', r.last_out ? timeIn(r.last_out, timeZone) : '',
    r.sessions, r.hours, r.late_min, r.early_min, r.variance, r.is_open ? 'Yes' : ''])
];

// Listens for "something changed". The message carries nothing; the page then asks the database itself. onLive says whether
// the live connection is up, so a page can ask more often while it is not.
export function onAttendanceChange(topic: string, changed: () => void, onLive: (live: boolean) => void): () => void {
  const supabase = getSupabase();
  const channel = supabase.channel(`qr-attendance:${topic}`);
  channel.on('broadcast', { event: 'changed' }, () => changed());
  channel.subscribe((status) => onLive(status === 'SUBSCRIBED'));
  return () => { supabase.removeChannel(channel); };
}
