import crypto from 'crypto';
import jwt from 'jsonwebtoken';
import { createClient } from '@supabase/supabase-js';
import type { Database } from '../../types/database';

const supabase = createClient<Database>(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export const PUBLIC_KEY = process.env.COMPLIANCE_PUBLIC_KEY || '';

export interface VerificationResult {
  verified: boolean;
  verification_result: 'verified' | 'invalid' | 'expired' | 'revoked' | 'forgery_attempt';
  company_id: string | null;
  compliance_score: number | null;
  issued_date: Date | null;
  expiry_date: Date | null;
  is_expired: boolean;
  verification_code: string;
  verification_timestamp: Date;
}

export interface VerifyOptions {
  certificate_id: string;
  verification_code?: string;
  verifier_id: string;
  verifier_type: 'bank' | 'insurer' | 'other';
}

/**
 * Verify a compliance certificate's authenticity and validity
 * Used by banks and insurers to confirm certificate before approving loans/policies
 */
export async function verifyComplianceCertificate(
  options: VerifyOptions
): Promise<VerificationResult> {
  if (!PUBLIC_KEY) {
    throw new Error('Public key not configured. Set COMPLIANCE_PUBLIC_KEY environment variable.');
  }

  // Retrieve certificate from database
  const { data: certificate, error: fetchError } = await supabase
    .from('compliance_insurance.compliance_certificates')
    .select('*')
    .eq('id', options.certificate_id)
    .single();

  if (fetchError || !certificate) {
    // Log failed verification attempt
    logVerificationAttempt({
      certificate_id: options.certificate_id,
      verifier_id: options.verifier_id,
      result: 'invalid',
      reason: 'Certificate not found',
    });

    return {
      verified: false,
      verification_result: 'invalid',
      company_id: null,
      compliance_score: null,
      issued_date: null,
      expiry_date: null,
      is_expired: false,
      verification_code: 'NOT_FOUND',
      verification_timestamp: new Date(),
    };
  }

  // Check if certificate is expired
  const expiryDate = new Date(certificate.expiry_date);
  const isExpired = expiryDate < new Date();

  if (isExpired) {
    logVerificationAttempt({
      certificate_id: options.certificate_id,
      verifier_id: options.verifier_id,
      result: 'expired',
      reason: 'Certificate has expired',
    });

    return {
      verified: false,
      verification_result: 'expired',
      company_id: certificate.company_id,
      compliance_score: certificate.compliance_score,
      issued_date: new Date(certificate.issued_date),
      expiry_date: expiryDate,
      is_expired: true,
      verification_code: 'EXPIRED',
      verification_timestamp: new Date(),
    };
  }

  // Check if certificate is revoked
  if (certificate.status === 'revoked') {
    logVerificationAttempt({
      certificate_id: options.certificate_id,
      verifier_id: options.verifier_id,
      result: 'revoked',
      reason: 'Certificate has been revoked',
    });

    return {
      verified: false,
      verification_result: 'revoked',
      company_id: certificate.company_id,
      compliance_score: certificate.compliance_score,
      issued_date: new Date(certificate.issued_date),
      expiry_date: expiryDate,
      is_expired: false,
      verification_code: 'REVOKED',
      verification_timestamp: new Date(),
    };
  }

  // Verify JWT signature
  let isJWTValid = false;
  try {
    jwt.verify(certificate.jwt_token, PUBLIC_KEY, {
      algorithms: ['RS256'],
      issuer: 'getly-compliance',
      audience: 'compliance-verifiers',
    });
    isJWTValid = true;
  } catch (error) {
    // JWT verification failed - possible forgery attempt
    logVerificationAttempt({
      certificate_id: options.certificate_id,
      verifier_id: options.verifier_id,
      result: 'forgery_attempt',
      reason: `JWT signature verification failed: ${error instanceof Error ? error.message : String(error)}`,
    });

    return {
      verified: false,
      verification_result: 'forgery_attempt',
      company_id: certificate.company_id,
      compliance_score: certificate.compliance_score,
      issued_date: new Date(certificate.issued_date),
      expiry_date: expiryDate,
      is_expired: false,
      verification_code: 'FORGERY_ATTEMPT',
      verification_timestamp: new Date(),
    };
  }

  // Verify cryptographic signature
  let isSignatureValid = false;
  try {
    const verifier = crypto.createVerify('RSA-SHA256');
    verifier.update(certificate.jwt_token);
    isSignatureValid = verifier.verify(PUBLIC_KEY, Buffer.from(certificate.cryptographic_signature, 'hex'));
  } catch (error) {
    // Signature verification failed
    logVerificationAttempt({
      certificate_id: options.certificate_id,
      verifier_id: options.verifier_id,
      result: 'forgery_attempt',
      reason: `Cryptographic signature verification failed: ${error instanceof Error ? error.message : String(error)}`,
    });

    return {
      verified: false,
      verification_result: 'forgery_attempt',
      company_id: certificate.company_id,
      compliance_score: certificate.compliance_score,
      issued_date: new Date(certificate.issued_date),
      expiry_date: expiryDate,
      is_expired: false,
      verification_code: 'INVALID_SIGNATURE',
      verification_timestamp: new Date(),
    };
  }

  if (!isJWTValid || !isSignatureValid) {
    logVerificationAttempt({
      certificate_id: options.certificate_id,
      verifier_id: options.verifier_id,
      result: 'invalid',
      reason: 'JWT or signature verification failed',
    });

    return {
      verified: false,
      verification_result: 'invalid',
      company_id: certificate.company_id,
      compliance_score: certificate.compliance_score,
      issued_date: new Date(certificate.issued_date),
      expiry_date: expiryDate,
      is_expired: false,
      verification_code: 'INVALID',
      verification_timestamp: new Date(),
    };
  }

  // Certificate is valid - log successful verification
  const verificationCode = crypto.randomBytes(16).toString('hex');
  logVerificationAttempt({
    certificate_id: options.certificate_id,
    verifier_id: options.verifier_id,
    result: 'verified',
    reason: 'Certificate signature and JWT verified successfully',
    verification_code: verificationCode,
  });

  return {
    verified: true,
    verification_result: 'verified',
    company_id: certificate.company_id,
    compliance_score: certificate.compliance_score,
    issued_date: new Date(certificate.issued_date),
    expiry_date: expiryDate,
    is_expired: false,
    verification_code: verificationCode,
    verification_timestamp: new Date(),
  };
}

/**
 * Quick verification using certificate verification hash
 * Faster than full crypto verification, used for cached results
 */
export async function quickVerifyHash(
  certificateId: string,
  verificationHash: string,
  verifierId: string
): Promise<boolean> {
  const { data: certificate, error } = await supabase
    .from('compliance_insurance.compliance_certificates')
    .select('verification_hash, status, expiry_date')
    .eq('id', certificateId)
    .single();

  if (error || !certificate) {
    return false;
  }

  const isExpired = new Date(certificate.expiry_date) < new Date();
  const isMatching = certificate.verification_hash === verificationHash;
  const isActive = certificate.status === 'active';

  if (isMatching && isActive && !isExpired) {
    logVerificationAttempt({
      certificate_id: certificateId,
      verifier_id: verifierId,
      result: 'verified',
      reason: 'Hash verification successful',
    });
    return true;
  }

  return false;
}

/**
 * Get verification history for a certificate
 */
export async function getVerificationHistory(
  certificateId: string,
  limit: number = 50
): Promise<any[]> {
  const { data, error } = await supabase
    .from('compliance_insurance.certificate_verification_audit')
    .select('*')
    .eq('certificate_id', certificateId)
    .order('verification_timestamp', { ascending: false })
    .limit(limit);

  if (error) {
    throw new Error(`Failed to get verification history: ${error.message}`);
  }

  return data || [];
}

/**
 * Check if verifier (bank/insurer) is allowed to verify this certificate
 */
export async function isVerifierAuthorized(
  verifierId: string,
  verifierType: 'bank' | 'insurer'
): Promise<boolean> {
  if (verifierType === 'bank') {
    const { data, error } = await supabase
      .from('compliance_insurance.bank_partnerships')
      .select('id')
      .eq('bank_code', verifierId)
      .eq('is_active', true)
      .single();

    return !error && !!data;
  }

  if (verifierType === 'insurer') {
    const { data, error } = await supabase
      .from('compliance_insurance.insurance_partnerships')
      .select('id')
      .eq('insurance_code', verifierId)
      .eq('is_active', true)
      .single();

    return !error && !!data;
  }

  return false;
}

/**
 * Log verification attempt for audit trail
 */
async function logVerificationAttempt(options: {
  certificate_id: string;
  verifier_id: string;
  result: 'verified' | 'invalid' | 'expired' | 'revoked' | 'forgery_attempt';
  reason: string;
  verification_code?: string;
}): Promise<void> {
  try {
    await supabase
      .from('compliance_insurance.certificate_verification_audit')
      .insert({
        certificate_id: options.certificate_id,
        verifier_id: options.verifier_id,
        verification_code: options.verification_code || crypto.randomBytes(8).toString('hex'),
        verification_result: options.result,
        compliance_proof: {
          reason: options.reason,
          timestamp: new Date().toISOString(),
        },
      });
  } catch (error) {
    console.error('Failed to log verification attempt:', error);
  }
}

export async function getComplianceScore(
  companyId: string,
  country: string
): Promise<{
  score: number;
  date: string;
  components: Record<string, number>;
} | null> {
  const { data, error } = await supabase.rpc(
    'rpc_get_compliance_score',
    {
      p_company_id: companyId,
      p_country: country,
    } as any
  );

  if (error || !data || data.length === 0) {
    return null;
  }

  const record = data[0];
  return {
    score: record.compliance_score,
    date: record.score_date,
    components: {
      regulatory_compliance: record.regulatory_compliance,
      audit_history: record.audit_history,
      financial_stability: record.financial_stability,
      operational_risk: record.operational_risk,
      market_behavior: record.market_behavior,
    },
  };
}
