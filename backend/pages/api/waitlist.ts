import { NextRequest, NextResponse } from 'next/server';
import { supabase } from '@/lib/supabase';
import { sendEmail, getWelcomeEmailTemplate } from '@/lib/email';

export const config = {
  runtime: 'nodejs' // Required for nodemailer
};

export default async function handler(req: NextRequest) {
  if (req.method !== 'POST') {
    return NextResponse.json(
      { error: 'Method not allowed' },
      { status: 405 }
    );
  }

  try {
    const body = await req.json();
    const { email } = body;

    // Validate email
    if (!email || !email.match(/^[^\s@]+@[^\s@]+\.[^\s@]+$/)) {
      return NextResponse.json(
        { error: 'Invalid email' },
        { status: 400 }
      );
    }

    // 1. SAVE TO SUPABASE WAITLIST
    const { data, error: dbError } = await supabase
      .from('waitlist')
      .insert([
        {
          email,
          created_at: new Date().toISOString(),
          status: 'pending',
          source: 'website'
        }
      ])
      .select();

    // Ignore duplicate errors (already exists)
    if (dbError && !dbError.message.includes('duplicate')) {
      console.error('Database error:', dbError);
      throw dbError;
    }

    // 2. SEND WELCOME EMAIL VIA SMTP
    const signupLink = `${process.env.NEXT_PUBLIC_APP_URL}/signup?email=${encodeURIComponent(email)}`;
    const emailTemplate = getWelcomeEmailTemplate(email, signupLink);

    const emailSent = await sendEmail(emailTemplate);

    if (!emailSent) {
      console.warn('Email failed but signup recorded:', email);
      // Don't fail the request - email will retry
    }

    // 3. TRACK EVENT
    await trackEvent('waitlist_signup', email);

    return NextResponse.json(
      {
        success: true,
        message: 'Signed up! Check your email for activation link.',
        email
      },
      { status: 200 }
    );
  } catch (error) {
    console.error('Waitlist error:', error);
    return NextResponse.json(
      { error: 'Internal server error' },
      { status: 500 }
    );
  }
}

async function trackEvent(eventName: string, email: string) {
  try {
    // Track in Supabase events table (optional)
    if (process.env.NEXT_PUBLIC_SUPABASE_URL) {
      await supabase
        .from('events')
        .insert([
          {
            event_name: eventName,
            email,
            created_at: new Date().toISOString()
          }
        ])
        .catch(err => console.log('Event tracking skipped:', err.message));
    }
  } catch (error) {
    console.error('Tracking error:', error);
    // Don't fail request if tracking fails
  }
}
