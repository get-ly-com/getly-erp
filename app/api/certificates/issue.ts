import { NextRequest, NextResponse } from 'next/server';
import { createClient } from '@supabase/supabase-js';
import { issueComplianceCertificate } from '../../../lib/certificates/issue-compliance-cert';
import type { Database } from '../../../types/database';

export async function POST(request: NextRequest) {
  try {
    // Get authorization header
    const authHeader = request.headers.get('authorization');
    if (!authHeader || !authHeader.startsWith('Bearer ')) {
      return NextResponse.json(
        { error: 'Missing or invalid authorization header' },
        { status: 401 }
      );
    }

    const token = authHeader.replace('Bearer ', '');

    // Create authenticated Supabase client
    const supabase = createClient<Database>(
      process.env.NEXT_PUBLIC_SUPABASE_URL!,
      process.env.SUPABASE_SERVICE_ROLE_KEY!
    );

    // Verify token and get user
    const { data: { user }, error: authError } = await supabase.auth.getUser(token);
    if (authError || !user) {
      return NextResponse.json(
        { error: 'Invalid or expired token' },
        { status: 401 }
      );
    }

    // Parse request body
    const body = await request.json();
    const { tenant_id, company_id, country, compliance_score } = body;

    // Validate required fields
    if (!tenant_id || !company_id || !country || compliance_score === undefined) {
      return NextResponse.json(
        {
          error: 'Missing required fields',
          required: ['tenant_id', 'company_id', 'country', 'compliance_score'],
        },
        { status: 400 }
      );
    }

    // Validate compliance score
    if (typeof compliance_score !== 'number' || compliance_score < 0 || compliance_score > 100) {
      return NextResponse.json(
        { error: 'Compliance score must be a number between 0 and 100' },
        { status: 400 }
      );
    }

    // Check user has access to tenant
    const { data: tenantAccess, error: accessError } = await supabase
      .from('public.tenants')
      .select('id')
      .eq('id', tenant_id)
      .single();

    if (accessError || !tenantAccess) {
      return NextResponse.json(
        { error: 'Unauthorized: tenant not found or access denied' },
        { status: 403 }
      );
    }

    // Issue certificate
    const certificate = await issueComplianceCertificate({
      tenant_id,
      company_id,
      country,
      compliance_score,
    });

    // Log certificate issuance event
    await supabase
      .from('audit_logs')
      .insert({
        tenant_id,
        user_id: user.id,
        action: 'certificate_issued',
        resource_type: 'compliance_certificate',
        resource_id: certificate.certificate_id,
        details: {
          company_id,
          country,
          compliance_score,
        },
        created_at: new Date().toISOString(),
      } as any);

    return NextResponse.json({
      success: true,
      certificate: {
        id: certificate.certificate_id,
        jwt_token: certificate.jwt_token,
        verification_hash: certificate.verification_hash,
        issued_date: certificate.issued_date.toISOString(),
        expiry_date: certificate.expiry_date.toISOString(),
        status: certificate.status,
        compliance_score,
      },
    });
  } catch (error) {
    console.error('Certificate issuance error:', error);
    return NextResponse.json(
      {
        error: 'Failed to issue certificate',
        details: error instanceof Error ? error.message : String(error),
      },
      { status: 500 }
    );
  }
}
