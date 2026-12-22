import type { NextApiRequest, NextApiResponse } from 'next';
import { interviewIcs, type CandidateInterview } from '@/lib/candidateCalendar';

// GET /api/candidate/<token>.ics?interview=<id>
// One interview as a calendar file. The secret in the link is the key; public.candidate_status checks it.
// Anything wrong gives the same 404, so the route says nothing about who exists.

const TOKEN = /^[0-9a-f]{64}$/;
const BASE = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, '');
const KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('X-Robots-Tag', 'noindex');
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    res.setHeader('Allow', 'GET, HEAD');
    return res.status(405).send('Use GET');
  }
  const token = String(req.query.file || '').replace(/\.ics$/, '');
  if (!TOKEN.test(token)) return res.status(404).send('Interview not found');
  if (!BASE || !KEY) return res.status(503).send('This part of the app isn’t set up yet');
  try {
    const response = await fetch(`${BASE}/rest/v1/rpc/candidate_status`, {
      method: 'POST',
      headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify({ p_token: token }),
      signal: AbortSignal.timeout(15000)
    });
    const data = response.ok ? await response.json() : null;
    const interview = data?.interviews?.find((row: CandidateInterview) => row.id === req.query.interview && row.status === 'scheduled');
    if (!interview) return res.status(404).send('Interview not found');
    res.setHeader('Content-Type', 'text/calendar; charset=utf-8');
    res.setHeader('Content-Disposition', 'attachment; filename="interview.ics"');
    return res.status(200).send(interviewIcs(interview, data.job, data.company));
  } catch (err) {
    console.error('candidate calendar:', err instanceof Error ? err.message : err);
    return res.status(502).send('We couldn’t reach the server. Please try again.');
  }
}
