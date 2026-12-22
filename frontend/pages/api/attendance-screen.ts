import type { NextApiRequest, NextApiResponse } from 'next';

// Remembers which attendance screen a tablet is (migration 8920). Safari clears what a page stores by itself after a week without a tap,
// and nobody taps a wall tablet. A cookie set by the server stays. It holds only what the tablet already has, and only this address gets it.
const NAME = 'erpjoy_attendance_screen';
const YEAR_S = 365 * 24 * 3600;
const PAIR = /^([0-9a-f]{64})\.([0-9a-f]{32})$/;

export default function handler(req: NextApiRequest, res: NextApiResponse): void {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method === 'GET') {
    const found = PAIR.exec(req.cookies[NAME] || '');
    res.status(200).json(found ? { key: found[1], screen: found[2] } : {});
    return;
  }
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'GET, POST');
    res.status(405).json({ error: 'Not allowed' });
    return;
  }
  // Another site must not be able to turn a tablet into its own screen
  const site = req.headers['sec-fetch-site'];
  if ((site && site !== 'same-origin') || !/^application\/json/.test(req.headers['content-type'] || '')) {
    res.status(403).json({ error: 'Not allowed' });
    return;
  }
  const pair = `${req.body?.key}.${req.body?.screen}`;
  if (!PAIR.test(pair)) {
    res.status(400).json({ error: 'Not a screen key' });
    return;
  }
  const secure = process.env.NODE_ENV === 'production' ? '; Secure' : '';
  res.setHeader('Set-Cookie', `${NAME}=${pair}; Path=/api/attendance-screen; Max-Age=${YEAR_S}; HttpOnly; SameSite=Strict${secure}`);
  res.status(204).end();
}
