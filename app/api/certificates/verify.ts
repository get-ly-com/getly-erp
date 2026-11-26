import { NextRequest, NextResponse } from 'next/server';
import { createClient } from '@supabase/supabase-js';
import { verifyComplianceCertificate, isVerifierAuthorized } from '../../../lib/certificates/verify-compliance';
import type { Database } from '../../../types/database';

export async function POST(request: NextRequest) {
  try {
    // Get API key from header (for bank/insurer integrations)
    const apiKey = request.headers.get('x-api-key');
    const verifierHeader = request.headers.get('x-verifier-id');
    const verifierTypeHeader = request.headers.get('x-verifier-type') as 'bank' | 'insurer' | null;

    // Parse request body
    const body = await request.json();
    const { certificate_id } = body;

    if (!certificate_id) {
      return NextResponse.json(
        { error: 'Missing certificate_id' },
        { status: 400 }
      );
    }

    // Determine verifier identity
    let verifierId = verifierHeader || '';
    let verifierType = verifierTypeHeader || 'other';

    // If using API key, look up verifier info
    if (apiKey && !verifierId) {
      const supabase = createClient<Database>(
        process.env.NEXT_PUBLIC_SUPABASE_URL!,
        process.env.SUPABASE_SERVICE_ROLE_KEY!
      );

      // Try to find bank
      const { data: bankData } = await supabase
        .from('compliance_insurance.bank_partnerships')
        .select('bank_code')
        .eq('api_key_encrypted', apiKey)
        .single();

      if (bankData) {
        verifierId = bankData.bank_code;
        verifierType = 'bank';
      } else {
        // Try to find insurer
        const { data: insurerData } = await supabase
          .from('compliance_insurance.insurance_partnerships')
          .select('insurance_code')
          .eq('api_key_encrypted', apiKey)
          .single();

        if (insurerData) {
          verifierId = insurerData.insurance_code;
          verifierType = 'insurer';
        }
      }
    }

    if (!verifierId) {
      return NextResponse.json(
        { error: 'Missing or invalid verifier identification (API key or x-verifier-id header)' },
        { status: 401 }
      );
    }

    // Check verifier is authorized
    const isAuthorized = await isVerifierAuthorized(verifierId, verifierType as 'bank' | 'insurer');
    if (!isAuthorized) {
      return NextResponse.json(
        { error: 'Verifier is not authorized or inactive' },
        { status: 403 }
      );
    }

    // Verify certificate
    const verification = await verifyComplianceCertificate({
      certificate_id,
      verifier_id: verifierId,
      verifier_type: verifierType as 'bank' | 'insurer',
    });

    // If verified, update partnership transaction metrics
    if (verification.verified) {
      const supabase = createClient<Database>(
        process.env.NEXT_PUBLIC_SUPABASE_URL!,
        process.env.SUPABASE_SERVICE_ROLE_KEY!
      );

      if (verifierType === 'bank') {
        // Update bank partnership metrics
        await supabase
          .from('compliance_insurance.bank_partnerships')
          .update({
            total_loans_verified: (parseInt(String(await supabase
              .from('compliance_insurance.bank_partnerships')
              .select('total_loans_verified')
              .eq('bank_code', verifierId)
              .single()
              .then(r => r.data?.total_loans_verified || 0)
            ))) + 1,
          } as any)
          .eq('bank_code', verifierId);
      } else if (verifierType === 'insurer') {
        // Update insurer partnership metrics
        await supabase
          .from('compliance_insurance.insurance_partnerships')
          .update({
            total_policies_issued: (parseInt(String(await supabase
              .from('compliance_insurance.insurance_partnerships')
              .select('total_policies_issued')
              .eq('insurance_code', verifierId)
              .single()
              .then(r => r.data?.total_policies_issued || 0)
            ))) + 1,
          } as any)
          .eq('insurance_code', verifierId);
      }
    }

    return NextResponse.json({
      verified: verification.verified,
      verification_result: verification.verification_result,
      verification_code: verification.verification_code,
      company_id: verification.company_id,
      compliance_score: verification.compliance_score,
      issued_date: verification.issued_date?.toISOString(),
      expiry_date: verification.expiry_date?.toISOString(),
      is_expired: verification.is_expired,
      verification_timestamp: verification.verification_timestamp.toISOString(),
    });
  } catch (error) {
    console.error('Certificate verification error:', error);
    return NextResponse.json(
      {
        error: 'Failed to verify certificate',
        details: error instanceof Error ? error.message : String(error),
      },
      { status: 500 }
    );
  }
}
