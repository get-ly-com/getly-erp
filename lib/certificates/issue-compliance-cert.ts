import crypto from 'crypto';
import jwt from 'jsonwebtoken';
import { createClient } from '@supabase/supabase-js';
import type { Database } from '../../types/database';

const supabase = createClient<Database>(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export interface CertificatePayload {
  company_id: string;
  country: string;
  compliance_score: number;
  issued_date: string;
  expiry_date: string;
  audit_data?: Record<string, any>;
}

export interface IssueCertificateOptions {
  tenant_id: string;
  company_id: string;
  country: string;
  compliance_score: number;
  audit_date?: string;
}

// In production, these would be loaded from secure key management (AWS KMS, Vault, etc.)
// For now, using placeholder - must be replaced with real RSA keys
const PRIVATE_KEY = process.env.COMPLIANCE_PRIVATE_KEY || '';
const PUBLIC_KEY = process.env.COMPLIANCE_PUBLIC_KEY || '';

export async function issueComplianceCertificate(
  options: IssueCertificateOptions
): Promise<{
  certificate_id: string;
  jwt_token: string;
  verification_hash: string;
  cryptographic_signature: string;
  issued_date: Date;
  expiry_date: Date;
  status: string;
}> {
  if (!PRIVATE_KEY) {
    throw new Error('Private key not configured. Set COMPLIANCE_PRIVATE_KEY environment variable.');
  }

  if (options.compliance_score < 0 || options.compliance_score > 100) {
    throw new Error('Compliance score must be between 0 and 100');
  }

  // Calculate expiry date (90 days from now)
  const issuedDate = new Date();
  const expiryDate = new Date(issuedDate);
  expiryDate.setDate(expiryDate.getDate() + 90);

  // Build JWT payload
  const payload: CertificatePayload = {
    company_id: options.company_id,
    country: options.country,
    compliance_score: options.compliance_score,
    issued_date: issuedDate.toISOString(),
    expiry_date: expiryDate.toISOString(),
  };

  // Create JWT token with RS256 algorithm (RSA with SHA-256)
  let jwtToken: string;
  try {
    jwtToken = jwt.sign(payload, PRIVATE_KEY, {
      algorithm: 'RS256',
      expiresIn: '90d',
      issuer: 'getly-compliance',
      subject: options.company_id,
      audience: 'compliance-verifiers',
    });
  } catch (error) {
    throw new Error(`Failed to sign JWT token: ${error instanceof Error ? error.message : String(error)}`);
  }

  // Generate verification hash (SHA-256 of company_id + country + timestamp)
  const hashInput = `${options.company_id}:${options.country}:${issuedDate.getTime()}`;
  const verificationHash = crypto
    .createHash('sha256')
    .update(hashInput)
    .digest('hex');

  // Create cryptographic signature (sign the JWT with RSA-2048)
  const signature = crypto
    .createSign('RSA-SHA256')
    .update(jwtToken)
    .sign(PRIVATE_KEY, 'hex');

  // Insert certificate via RPC
  const { data, error } = await supabase.rpc(
    'rpc_issue_compliance_certificate',
    {
      p_tenant_id: options.tenant_id,
      p_company_id: options.company_id,
      p_country: options.country,
      p_compliance_score: options.compliance_score,
    } as any
  );

  if (error) {
    throw new Error(`Failed to issue certificate: ${error.message}`);
  }

  if (!data || data.length === 0) {
    throw new Error('Failed to issue certificate: no response from database');
  }

  const certificate = data[0];

  return {
    certificate_id: certificate.certificate_id,
    jwt_token: jwtToken,
    verification_hash: verificationHash,
    cryptographic_signature: signature,
    issued_date: issuedDate,
    expiry_date: expiryDate,
    status: 'active',
  };
}

export async function regenerateComplianceCertificate(
  options: IssueCertificateOptions
): Promise<{
  certificate_id: string;
  jwt_token: string;
  verification_hash: string;
  cryptographic_signature: string;
  issued_date: Date;
  expiry_date: Date;
  status: string;
}> {
  // Check if company already has an active certificate
  const { data: existingCerts, error: selectError } = await supabase
    .from('compliance_insurance.compliance_certificates')
    .select('*')
    .eq('company_id', options.company_id)
    .eq('country', options.country)
    .eq('status', 'active')
    .single();

  if (!selectError && existingCerts) {
    // Revoke old certificate
    await supabase
      .from('compliance_insurance.compliance_certificates')
      .update({ status: 'revoked' })
      .eq('id', existingCerts.id);
  }

  // Issue new certificate
  return issueComplianceCertificate(options);
}

export async function getRenewalDueDate(certificateId: string): Promise<Date | null> {
  const { data, error } = await supabase
    .from('compliance_insurance.compliance_certificates')
    .select('expiry_date')
    .eq('id', certificateId)
    .single();

  if (error || !data) {
    return null;
  }

  return new Date(data.expiry_date);
}

export async function getActiveCertificateForCompany(
  tenantId: string,
  companyId: string,
  country: string
): Promise<any | null> {
  const { data, error } = await supabase
    .from('compliance_insurance.compliance_certificates')
    .select('*')
    .eq('tenant_id', tenantId)
    .eq('company_id', companyId)
    .eq('country', country)
    .eq('status', 'active')
    .single();

  if (error || !data) {
    return null;
  }

  return data;
}

export async function listCertificatesForCompany(companyId: string): Promise<any[]> {
  const { data, error } = await supabase
    .from('compliance_insurance.compliance_certificates')
    .select('*')
    .eq('company_id', companyId)
    .order('issued_date', { ascending: false });

  if (error) {
    throw new Error(`Failed to list certificates: ${error.message}`);
  }

  return data || [];
}
