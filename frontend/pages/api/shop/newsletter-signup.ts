import { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';

const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL || '';
const supabaseKey = process.env.SUPABASE_SERVICE_ROLE_KEY || '';
const resendKey = process.env.RESEND_KEY || '';

export default async function handler(
  req: NextApiRequest,
  res: NextApiResponse
) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { email, name, tenantId } = req.body;

  if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
    return res.status(400).json({ error: 'Invalid email address' });
  }

  try {
    // Get tenant from request (from shop cookie or header)
    // For now, we'll extract from query or body - in production, verify auth
    const tenant = tenantId || req.headers['x-tenant-id'] as string;

    if (!tenant) {
      return res.status(400).json({ error: 'Missing tenant ID' });
    }

    const supabase = createClient(supabaseUrl, supabaseKey);

    // Call the newsletter signup RPC
    const { data, error: rpcError } = await supabase
      .rpc('newsletter_signup', {
        p_tenant_id: tenant,
        p_email: email.toLowerCase(),
        p_name: name || null
      });

    if (rpcError) {
      console.error('RPC error:', rpcError);
      return res.status(400).json({ error: rpcError.message });
    }

    if (data?.error) {
      return res.status(400).json({ error: data.error });
    }

    // Send welcome email via Resend
    if (resendKey) {
      try {
        await fetch('https://api.resend.com/emails', {
          method: 'POST',
          headers: {
            'Authorization': `Bearer ${resendKey}`,
            'Content-Type': 'application/json'
          },
          body: JSON.stringify({
            from: 'noreply@get-ly.com',
            to: email,
            subject: 'Welcome to our newsletter',
            html: `
              <h2>Welcome!</h2>
              <p>Thanks for joining our list. We'll keep you updated with news about new products and exclusive offers.</p>
              <p>Best regards,<br>The team</p>
            `
          })
        }).catch(err => console.error('Resend error:', err));
      } catch (err) {
        console.error('Email sending failed:', err);
        // Don't fail the signup if email fails
      }
    }

    return res.status(200).json(data);
  } catch (error) {
    console.error('Newsletter signup error:', error);
    return res.status(500).json({ error: 'Internal server error' });
  }
}
