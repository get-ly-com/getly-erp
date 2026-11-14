import { NextRequest, NextResponse } from 'next/server';
import { supabase } from '@/lib/supabase';

// Public endpoint for pixel tracking (no auth required)
export async function POST(req: NextRequest) {
  try {
    const body = await req.json();
    const {
      landing_page_id,
      event_type,
      session_id,
      user_id,
      event_data = {},
    } = body;

    if (!landing_page_id || !event_type || !session_id) {
      return NextResponse.json({ error: 'Missing required fields' }, { status: 400 });
    }

    // Get tenant_id from landing page
    const { data: landing_page } = await supabase
      .from('landing_pages')
      .select('tenant_id')
      .eq('id', landing_page_id)
      .single();

    if (!landing_page) {
      return NextResponse.json({ error: 'Landing page not found' }, { status: 404 });
    }

    // Extract UTM params from request
    const utm_params = {
      source: req.nextUrl.searchParams.get('utm_source'),
      medium: req.nextUrl.searchParams.get('utm_medium'),
      campaign: req.nextUrl.searchParams.get('utm_campaign'),
      content: req.nextUrl.searchParams.get('utm_content'),
      term: req.nextUrl.searchParams.get('utm_term'),
    };

    const device_info = {
      user_agent: req.headers.get('user-agent'),
    };

    const ip_address = req.headers.get('x-forwarded-for') ||
                      req.headers.get('x-real-ip') ||
                      'unknown';

    const referrer = req.headers.get('referer') || '';

    // Create tracking event
    const { data: event, error } = await supabase
      .from('tracking_events')
      .insert([{
        tenant_id: landing_page.tenant_id,
        landing_page_id,
        event_type,
        session_id,
        user_id,
        event_data,
        utm_params: Object.fromEntries(
          Object.entries(utm_params).filter(([_, v]) => v !== null)
        ),
        device_info,
        ip_address,
        referrer,
      }])
      .select()
      .single();

    if (error) {
      console.error('Tracking error:', error);
      // Still return success (pixel endpoints should not fail)
      return new Response('1x1', {
        status: 200,
        headers: { 'Content-Type': 'image/gif' },
      });
    }

    // Return transparent 1x1 pixel GIF
    return new Response(
      Buffer.from('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7', 'base64'),
      {
        status: 200,
        headers: {
          'Content-Type': 'image/gif',
          'Cache-Control': 'no-cache, no-store, must-revalidate',
        },
      }
    );
  } catch (err) {
    console.error('Pixel tracking error:', err);
    // Always return success for pixel endpoints
    return new Response('1x1', {
      status: 200,
      headers: { 'Content-Type': 'image/gif' },
    });
  }
}

// GET endpoint for <img> tag tracking
export async function GET(req: NextRequest) {
  try {
    const landing_page_id = req.nextUrl.searchParams.get('lpid');
    const event_type = req.nextUrl.searchParams.get('type') || 'pageview';
    const session_id = req.nextUrl.searchParams.get('sid');

    if (!landing_page_id || !session_id) {
      return new Response('1x1', {
        status: 200,
        headers: { 'Content-Type': 'image/gif' },
      });
    }

    // Get tenant_id from landing page
    const { data: landing_page } = await supabase
      .from('landing_pages')
      .select('tenant_id')
      .eq('id', landing_page_id)
      .single();

    if (!landing_page) {
      return new Response('1x1', {
        status: 200,
        headers: { 'Content-Type': 'image/gif' },
      });
    }

    // Extract UTM params
    const utm_params: { [key: string]: string | null } = {};
    ['utm_source', 'utm_medium', 'utm_campaign', 'utm_content', 'utm_term'].forEach(param => {
      const value = req.nextUrl.searchParams.get(param);
      if (value) utm_params[param] = value;
    });

    // Create tracking event
    await supabase
      .from('tracking_events')
      .insert([{
        tenant_id: landing_page.tenant_id,
        landing_page_id,
        event_type,
        session_id,
        utm_params,
        device_info: { user_agent: req.headers.get('user-agent') },
        ip_address: req.headers.get('x-forwarded-for') || 'unknown',
        referrer: req.headers.get('referer') || '',
      }]);

    // Return transparent 1x1 pixel GIF
    return new Response(
      Buffer.from('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7', 'base64'),
      {
        status: 200,
        headers: {
          'Content-Type': 'image/gif',
          'Cache-Control': 'no-cache, no-store, must-revalidate',
        },
      }
    );
  } catch (err) {
    console.error('Pixel GET tracking error:', err);
    return new Response('1x1', {
      status: 200,
      headers: { 'Content-Type': 'image/gif' },
    });
  }
}
