import { NextRequest, NextResponse } from 'next/server';
import { createClient } from '@supabase/supabase-js';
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
    const { certificate_id, format = 'json' } = body;

    if (!certificate_id) {
      return NextResponse.json(
        { error: 'Missing certificate_id' },
        { status: 400 }
      );
    }

    // Get certificate details
    const { data: certificate, error: certError } = await supabase
      .from('compliance_insurance.compliance_certificates')
      .select('*')
      .eq('id', certificate_id)
      .single();

    if (certError || !certificate) {
      return NextResponse.json(
        { error: 'Certificate not found' },
        { status: 404 }
      );
    }

    // Get compliance report via RPC
    const { data: reportData, error: reportError } = await supabase.rpc(
      'rpc_generate_compliance_report_for_lender',
      {
        p_company_id: certificate.company_id,
      } as any
    );

    if (reportError || !reportData || reportData.length === 0) {
      return NextResponse.json(
        { error: 'Failed to generate report' },
        { status: 500 }
      );
    }

    const report = reportData[0];

    // Get verification history
    const { data: verificationHistory } = await supabase
      .from('compliance_insurance.certificate_verification_audit')
      .select('*')
      .eq('certificate_id', certificate_id)
      .order('verification_timestamp', { ascending: false })
      .limit(10);

    // Build comprehensive report object
    const exportData = {
      certificate: {
        id: certificate.id,
        issued_date: certificate.issued_date,
        expiry_date: certificate.expiry_date,
        compliance_score: certificate.compliance_score,
        country: certificate.country,
        status: certificate.status,
      },
      company: {
        id: certificate.company_id,
      },
      compliance_summary: report.compliance_summary,
      audit_history: report.audit_history,
      risk_assessment: report.risk_assessment,
      verification_history: verificationHistory?.map(v => ({
        verification_result: v.verification_result,
        verification_timestamp: v.verification_timestamp,
        verifier_id: v.verifier_id,
      })) || [],
      report_generated_at: new Date().toISOString(),
      report_valid_until: new Date(Date.now() + 90 * 24 * 60 * 60 * 1000).toISOString(), // 90 days
    };

    // Return based on requested format
    if (format === 'pdf') {
      // In production, use a library like PDFKit or html2pdf
      // For now, return JSON that can be converted to PDF client-side
      return NextResponse.json({
        message: 'PDF export requires client-side generation',
        export_data: exportData,
        format: 'json_for_pdf_conversion',
      });
    }

    // Default JSON format
    return NextResponse.json({
      success: true,
      export_data: exportData,
      format: 'json',
    });
  } catch (error) {
    console.error('Certificate export error:', error);
    return NextResponse.json(
      {
        error: 'Failed to export certificate',
        details: error instanceof Error ? error.message : String(error),
      },
      { status: 500 }
    );
  }
}
