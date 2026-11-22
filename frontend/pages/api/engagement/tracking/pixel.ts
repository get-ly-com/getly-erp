import { ENGAGEMENT_API_LIVE, engagementNotReady } from '@/lib/engagement';
import type { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (!ENGAGEMENT_API_LIVE) return engagementNotReady(res);
  if (req.method === 'POST') {
    return handlePostTracking(req, res);
  }
  if (req.method === 'GET') {
    return handleGetTracking(req, res);
  }

  return res.status(405).json({ error: 'Method not allowed' });
}

async function handlePostTracking(req: NextApiRequest, res: NextApiResponse) {
  try {
    const { landing_page_id, event_type, session_id, user_id, event_data = {} } = req.body;

    if (!landing_page_id || !event_type || !session_id) {
      return res.status(200).json({ pixel: true }); // Always return success for pixels
    }

    const { data: landing_page } = await supabase
      .from('landing_pages')
      .select('tenant_id')
      .eq('id', landing_page_id)
      .single();

    if (!landing_page) {
      return res.status(200).json({ pixel: true });
    }

    const utm_params: Record<string, string> = {};
    ['utm_source', 'utm_medium', 'utm_campaign', 'utm_content', 'utm_term'].forEach(p => {
      if (req.query[p]) utm_params[p] = req.query[p] as string;
    });

    const device_info = { user_agent: req.headers['user-agent'] };
    const ip_address = (req.headers['x-forwarded-for'] as string) || 'unknown';
    const referrer = (req.headers['referer'] as string) || '';

    await supabase
      .from('tracking_events')
      .insert([{
        tenant_id: landing_page.tenant_id,
        landing_page_id,
        event_type,
        session_id,
        user_id,
        event_data,
        utm_params,
        device_info,
        ip_address,
        referrer,
      }]);

    // Return pixel GIF
    const pixel = Buffer.from(
      'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
      'base64'
    );

    res.setHeader('Content-Type', 'image/gif');
    res.setHeader('Cache-Control', 'no-cache, no-store, must-revalidate');
    return res.status(200).send(pixel);
  } catch (err) {
    console.error('Pixel tracking error:', err);
    // Always return pixel even on error
    const pixel = Buffer.from(
      'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
      'base64'
    );
    res.setHeader('Content-Type', 'image/gif');
    return res.status(200).send(pixel);
  }
}

async function handleGetTracking(req: NextApiRequest, res: NextApiResponse) {
  try {
    const { lpid, type = 'pageview', sid } = req.query;

    if (!lpid || !sid) {
      const pixel = Buffer.from(
        'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
        'base64'
      );
      res.setHeader('Content-Type', 'image/gif');
      return res.status(200).send(pixel);
    }

    const { data: landing_page } = await supabase
      .from('landing_pages')
      .select('tenant_id')
      .eq('id', lpid as string)
      .single();

    if (!landing_page) {
      const pixel = Buffer.from(
        'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
        'base64'
      );
      res.setHeader('Content-Type', 'image/gif');
      return res.status(200).send(pixel);
    }

    const utm_params: Record<string, string> = {};
    ['utm_source', 'utm_medium', 'utm_campaign', 'utm_content', 'utm_term'].forEach(p => {
      if (req.query[p]) utm_params[p] = req.query[p] as string;
    });

    await supabase
      .from('tracking_events')
      .insert([{
        tenant_id: landing_page.tenant_id,
        landing_page_id: lpid as string,
        event_type: (type as string) || 'pageview',
        session_id: sid as string,
        utm_params,
        device_info: { user_agent: req.headers['user-agent'] },
        ip_address: (req.headers['x-forwarded-for'] as string) || 'unknown',
        referrer: (req.headers['referer'] as string) || '',
      }]);

    const pixel = Buffer.from(
      'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
      'base64'
    );

    res.setHeader('Content-Type', 'image/gif');
    res.setHeader('Cache-Control', 'no-cache, no-store, must-revalidate');
    return res.status(200).send(pixel);
  } catch (err) {
    console.error('Pixel GET tracking error:', err);
    const pixel = Buffer.from(
      'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
      'base64'
    );
    res.setHeader('Content-Type', 'image/gif');
    return res.status(200).send(pixel);
  }
}
