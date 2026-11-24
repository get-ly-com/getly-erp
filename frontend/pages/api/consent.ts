import { NextRequest, NextResponse } from 'next/server';

interface ConsentRequest {
  session_id: string;
  ga: boolean;
  gtm: boolean;
  meta: boolean;
  tiktok: boolean;
  ip_address?: string;
  user_agent?: string;
}

export async function POST(request: NextRequest) {
  try {
    const body: ConsentRequest = await request.json();

    // Validate required fields
    if (!body.session_id) {
      return NextResponse.json(
        { error: 'session_id is required' },
        { status: 400 }
      );
    }

    // Get client IP
    const ip_address = body.ip_address ||
      request.headers.get('x-forwarded-for')?.split(',')[0].trim() ||
      request.headers.get('x-real-ip') ||
      request.headers.get('cf-connecting-ip') ||
      'unknown';

    const user_agent = body.user_agent || request.headers.get('user-agent') || 'unknown';

    // Call the Supabase RPC function
    const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
    const supabaseKey = process.env.SUPABASE_SERVICE_ROLE_KEY;

    if (!supabaseUrl || !supabaseKey) {
      console.error('Missing Supabase configuration');
      // Don't fail the request - localStorage is sufficient
      return NextResponse.json(
        { success: true, message: 'Consent stored locally' },
        { status: 200 }
      );
    }

    const response = await fetch(`${supabaseUrl}/rest/v1/rpc/set_cookie_consent`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        apikey: supabaseKey,
        Authorization: `Bearer ${supabaseKey}`,
      },
      body: JSON.stringify({
        p_session_id: body.session_id,
        p_ga: body.ga,
        p_gtm: body.gtm,
        p_meta: body.meta,
        p_tiktok: body.tiktok,
        p_ip_address: ip_address,
        p_user_agent: user_agent,
      }),
    });

    if (!response.ok) {
      const errorText = await response.text();
      console.error('Supabase RPC error:', errorText);
      // Still return success since localStorage has the data
      return NextResponse.json(
        { success: true, message: 'Consent stored locally (database unavailable)' },
        { status: 200 }
      );
    }

    const data = await response.json();

    return NextResponse.json(
      {
        success: true,
        message: 'Consent recorded successfully',
        consent_id: data?.[0]?.consent_id,
      },
      { status: 200 }
    );
  } catch (error) {
    console.error('Error processing consent:', error);
    // Don't fail - return success since localStorage has the data
    return NextResponse.json(
      { success: true, message: 'Consent stored locally' },
      { status: 200 }
    );
  }
}

export async function GET(request: NextRequest) {
  try {
    const sessionId = request.nextUrl.searchParams.get('session_id');

    if (!sessionId) {
      return NextResponse.json(
        { error: 'session_id query parameter is required' },
        { status: 400 }
      );
    }

    const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
    const supabaseKey = process.env.SUPABASE_SERVICE_ROLE_KEY;

    if (!supabaseUrl || !supabaseKey) {
      return NextResponse.json(
        { error: 'Supabase not configured' },
        { status: 500 }
      );
    }

    const response = await fetch(`${supabaseUrl}/rest/v1/rpc/get_cookie_consent`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        apikey: supabaseKey,
        Authorization: `Bearer ${supabaseKey}`,
      },
      body: JSON.stringify({
        p_session_id: sessionId,
      }),
    });

    if (!response.ok) {
      return NextResponse.json(
        { error: 'Failed to retrieve consent' },
        { status: response.status }
      );
    }

    const data = await response.json();

    if (!data || data.length === 0) {
      return NextResponse.json(
        { found: false, message: 'No consent record found' },
        { status: 200 }
      );
    }

    return NextResponse.json(
      {
        found: true,
        consent: data[0],
      },
      { status: 200 }
    );
  } catch (error) {
    console.error('Error retrieving consent:', error);
    return NextResponse.json(
      { error: 'Internal server error' },
      { status: 500 }
    );
  }
}
