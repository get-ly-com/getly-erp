// A candidate's interview as a calendar file (RFC 5545), for the "Add to calendar" button on their status page.
export type CandidateInterview = {
  id: string; starts_at: string; minutes: number; kind: 'video' | 'phone' | 'on_site'; status: 'scheduled' | 'cancelled'; place: string | null;
};

const MAX_LINE_BYTES = 75;
const stamp = (at: Date) => at.toISOString().replace(/[-:]/g, '').replace(/\.\d{3}/, '');
const escapeText = (value: string) => value.replace(/\\/g, '\\\\').replace(/\r\n|\r|\n/g, '\\n').replace(/([;,])/g, '\\$1');

// Long lines are split at 75 bytes, never inside a character
const fold = (line: string): string => {
  const parts: string[] = [];
  let part = '';
  for (const char of line) {
    if (Buffer.byteLength(part + char) > MAX_LINE_BYTES) {
      parts.push(part);
      part = ` ${char}`;
    } else {
      part += char;
    }
  }
  return [...parts, part].join('\r\n');
};

export const interviewIcs = (interview: CandidateInterview, job: string, company: string, now = new Date()): string => {
  const start = new Date(interview.starts_at);
  const end = new Date(start.getTime() + interview.minutes * 60_000);
  const how = { video: 'Video call', phone: 'Phone call', on_site: 'In person' }[interview.kind];
  return [
    'BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//ErpJoy//Recruitment//EN', 'CALSCALE:GREGORIAN', 'METHOD:PUBLISH',
    'BEGIN:VEVENT',
    `UID:interview-${interview.id}@erpjoy.com`,
    `DTSTAMP:${stamp(now)}`,
    `DTSTART:${stamp(start)}`,
    `DTEND:${stamp(end)}`,
    `SUMMARY:${escapeText(`Interview: ${job} at ${company}`)}`,
    `DESCRIPTION:${escapeText([how, interview.place].filter(Boolean).join('\n'))}`,
    ...(interview.place ? [`LOCATION:${escapeText(interview.place)}`] : []),
    'BEGIN:VALARM', 'ACTION:DISPLAY', 'DESCRIPTION:Interview soon', 'TRIGGER:-PT1H', 'END:VALARM',
    'END:VEVENT', 'END:VCALENDAR'
  ].map(fold).join('\r\n') + '\r\n';
};
