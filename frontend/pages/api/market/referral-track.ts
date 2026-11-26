import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, sendError } from '@/lib/serverDb';

// GET /api/market/referral-track?token=X
// Track a click on a referral link (no auth needed, public endpoint)

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    if (req.method !== 'GET') {
      return res.status(405).json({ error: 'Method not allowed' });
    }

    const { token } = req.query;
    if (!token || typeof token !== 'string') {
      throw new RouteError('token required', 400);
    }

    const supabase = require('@supabase/supabase-js');
    const client = new supabase.createClient(
      process.env.NEXT_PUBLIC_SUPABASE_URL || '',
      process.env.SUPABASE_SERVICE_KEY || ''
    );

    const ipAddress = req.headers['x-forwarded-for']?.toString().split(',')[0] || req.socket.remoteAddress;
    const userAgent = req.headers['user-agent'] || '';

    const { error } = await client.schema('market').rpc('track_referral_click', {
      p_token: token,
      p_ip_address: ipAddress,
      p_user_agent: userAgent,
    });

    if (error) {
      return res.status(404).json({ error: 'Not found' });
    }

    // Return a 1x1 tracking pixel
    res.setHeader('Content-Type', 'image/gif');
    res.setHeader('Cache-Control', 'no-cache, no-store');
    res.send(Buffer.from('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7', 'base64'));
  } catch (err) {
    sendError(res, err);
  }
}
