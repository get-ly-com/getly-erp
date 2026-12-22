import assert from 'node:assert/strict';
import test from 'node:test';
import { interviewIcs, type CandidateInterview } from '../lib/candidateCalendar.ts';

const interview: CandidateInterview = {
  id: '11111111-1111-1111-1111-111111111111', starts_at: '2027-01-05T10:00:00+00:00', minutes: 45, kind: 'on_site', status: 'scheduled', place: 'Unit 4, High St; Leeds'
};
const now = new Date('2026-12-22T00:00:00Z');

test('writes the start and end in UTC', () => {
  const ics = interviewIcs({ ...interview, starts_at: '2027-01-05T12:00:00+02:00' }, 'Baker', 'Acme', now);
  assert.match(ics, /\r\nDTSTART:20270105T100000Z\r\nDTEND:20270105T104500Z\r\n/);
});

test('escapes commas, semicolons and line breaks so text cannot add calendar lines', () => {
  const ics = interviewIcs(interview, 'Baker\r\nATTENDEE:evil', 'Acme', now);
  assert.match(ics, /LOCATION:Unit 4\\, High St\\; Leeds/);
  assert.doesNotMatch(ics, /\r\nATTENDEE/);
});

test('keeps every line within 75 bytes without breaking characters', () => {
  const company = 'شركة المخابز الكبرى '.repeat(8).trim();
  const ics = interviewIcs(interview, 'Baker', company, now);
  for (const line of ics.split('\r\n')) assert.ok(Buffer.byteLength(line) <= 75);
  assert.ok(ics.replace(/\r\n /g, '').includes(company));
});

test('leaves out the location when there is none', () => {
  assert.doesNotMatch(interviewIcs({ ...interview, place: null }, 'Baker', 'Acme', now), /LOCATION/);
});
