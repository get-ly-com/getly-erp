import type { NextApiRequest, NextApiResponse } from 'next';

// The visitor's country for the web shop's geo rules (Shop > Geo rules). Vercel adds the country of the
// visitor's IP address to every request; nothing is stored. Returns null when it is not known (local runs).
export default function handler(req: NextApiRequest, res: NextApiResponse) {
  const raw = req.headers['x-vercel-ip-country'];
  const country = (Array.isArray(raw) ? raw[0] : raw || '').toUpperCase();
  res.setHeader('Cache-Control', 'private, no-store');
  res.status(200).json({ country: /^[A-Z]{2}$/.test(country) ? country : null });
}
