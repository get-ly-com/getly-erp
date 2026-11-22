import { randomUUID } from 'crypto';
import type { NextApiRequest, NextApiResponse } from 'next';
import { complianceCheck, complianceCsid, productionCsid, readResult } from '@/lib/zatca/api';
import { sellerOf } from '@/lib/zatca/build';
import { buildCsr, certFromToken, certInfo, demoCertificate, newKeyPair } from '@/lib/zatca/certs';
import { complianceDocs } from '@/lib/zatca/samples';
import { FIRST_PIH, signDocument } from '@/lib/zatca/sign';
import { Context, handle, HttpError, isUuid, srv, userClient } from '@/lib/zatca/server';

// ZATCA onboarding for one company, one step per call so the screen can show progress:
//   compliance  new secp256k1 key + CSR, sent with the one-time password -> compliance CSID
//   checks      the sample invoice, credit note and debit note for each invoice type, signed with
//               the compliance CSID and sent to /compliance/invoices
//   production  exchange the compliance CSID for the production CSID
// Source: ZATCA Fatoora onboarding guide and developer portal API (V2). The developer portal
// (environment "developer") accepts the test OTP 123345 and needs no real taxpayer account.
// The key and secrets go straight to Vault through einvoice.srv_onboarding; the OTP is not kept.

export const config = { maxDuration: 60 };

const egsName = (tenant: string) => `Get-ly-${tenant.slice(0, 8)}`;

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, step, otp } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  const db = userClient(req);
  const ctx = await srv<Context>(db, 'srv_context', { p_tenant: tenant });
  const p = ctx.profile;
  const log = (ok: boolean, message: string, detail?: unknown) => ({ event: { step, ok, message, detail } });

  if (ctx.is_demo) {
    // The demo company never calls ZATCA. It gets a local key and a certificate that says it is a demo.
    const key = newKeyPair();
    const cert = Buffer.from(demoCertificate(key.privatePem, egsName(tenant))).toString('base64');
    await srv(db, 'srv_onboarding', {
      p_tenant: tenant,
      p_data: {
        private_key: key.privatePem, egs_serial: `1-Get-ly|2-1.0|3-${randomUUID()}`, compliance_cert: cert, production_cert: cert,
        compliance_request_id: 'demo', production_request_id: 'demo', compliance_secret: 'demo', production_secret: 'demo',
        compliance_checks: [], status: 'active',
        ...log(true, 'Demo onboarding finished with a local demo certificate. Nothing was sent to ZATCA.')
      }
    });
    res.json({ status: 'active', demo: true });
    return;
  }

  if (step === 'compliance') {
    const code = String(otp || '').trim();
    if (!/^\d{6}$/.test(code)) throw new HttpError(400, 'Enter the 6-digit one-time password from the Fatoora portal');
    const key = newKeyPair();
    const serial = `1-Get-ly|2-1.0|3-${randomUUID()}`;
    const csr = buildCsr({
      environment: p.environment, commonName: egsName(tenant), serial,
      organization: p.seller_name, organizationUnit: p.branch_name, vatNumber: p.vat_number, invoiceTypes: p.invoice_types,
      location: p.location || `${p.building} ${p.street}, ${p.district}, ${p.city}`, industry: p.industry
    }, key.privatePem);
    const r = await complianceCsid(p.environment, csr, code);
    if (!r.ok || !r.body?.binarySecurityToken) {
      const read = readResult(r);
      const message = r.status === 400 && /otp/i.test(JSON.stringify(r.body)) ? 'ZATCA didn’t accept that one-time password. They last an hour; get a new one from the Fatoora portal.'
        : r.status === 0 ? 'ZATCA couldn’t be reached. Please try again in a minute.'
        : `ZATCA didn’t issue a compliance certificate (${read.errors.map((e) => e.message).join('; ') || `HTTP ${r.status}`})`;
      await srv(db, 'srv_onboarding', { p_tenant: tenant, p_data: log(false, message, { http_status: r.status, body: r.body }) });
      throw new HttpError(400, message);
    }
    await srv(db, 'srv_onboarding', {
      p_tenant: tenant,
      p_data: {
        private_key: key.privatePem, egs_serial: serial, compliance_request_id: String(r.body.requestID),
        compliance_cert: r.body.binarySecurityToken, compliance_secret: r.body.secret, compliance_checks: null,
        production_cert: null, production_request_id: null, production_secret: null, status: 'compliance',
        ...log(true, `Compliance certificate issued (request ${r.body.requestID}).`)
      }
    });
    res.json({ status: 'compliance' });
    return;
  }

  if (step === 'checks') {
    if (!ctx.private_key || !p.compliance_cert || !ctx.compliance_secret) throw new HttpError(400, 'Get the compliance certificate first');
    const cert = certFromToken(p.compliance_cert);
    const docs = complianceDocs(sellerOf(p), p.invoice_types, new Date());
    let pih = FIRST_PIH;
    const results = [];
    for (let i = 0; i < docs.length; i++) {
      const { label, doc } = docs[i];
      doc.icv = i + 1;
      doc.pih = pih;
      const signed = signDocument(doc, cert, ctx.private_key, { developerPortal: p.environment === 'developer' });
      pih = signed.hash;
      const r = await complianceCheck(p.environment, p.compliance_cert, ctx.compliance_secret, { hash: signed.hash, uuid: doc.uuid, xml: signed.xml });
      const read = readResult(r);
      results.push({ label, ok: r.ok && !read.errors.length, http_status: r.status, status: read.status, warnings: read.warnings, errors: read.errors });
    }
    const passed = results.every((r) => r.ok);
    await srv(db, 'srv_onboarding', {
      p_tenant: tenant,
      p_data: {
        compliance_checks: results, status: passed ? 'checks_passed' : 'compliance',
        ...log(passed, passed ? `All ${results.length} compliance checks passed.` : `${results.filter((r) => !r.ok).length} of ${results.length} compliance checks failed.`)
      }
    });
    res.json({ status: passed ? 'checks_passed' : 'compliance', results });
    return;
  }

  if (step === 'production') {
    if (p.status !== 'checks_passed' && p.status !== 'active') throw new HttpError(400, 'Pass the compliance checks first');
    if (!p.compliance_cert || !ctx.compliance_secret || !p.compliance_request_id) throw new HttpError(400, 'Get the compliance certificate first');
    const r = await productionCsid(p.environment, p.compliance_cert, ctx.compliance_secret, p.compliance_request_id);
    if (!r.ok || !r.body?.binarySecurityToken) {
      const read = readResult(r);
      const message = `ZATCA didn’t issue the production certificate (${read.errors.map((e) => e.message).join('; ') || `HTTP ${r.status}`})`;
      await srv(db, 'srv_onboarding', { p_tenant: tenant, p_data: log(false, message, { http_status: r.status, body: r.body }) });
      throw new HttpError(400, message);
    }
    let expires: string | null = null;
    try { expires = certInfo(certFromToken(r.body.binarySecurityToken)).notAfter; } catch { /* still usable */ }
    await srv(db, 'srv_onboarding', {
      p_tenant: tenant,
      p_data: {
        production_cert: r.body.binarySecurityToken, production_secret: r.body.secret, production_request_id: String(r.body.requestID),
        cert_expires_at: expires, status: 'active',
        ...log(true, `Production certificate issued${expires ? `, valid until ${expires.slice(0, 10)}` : ''}. E-invoices can now be sent.`)
      }
    });
    res.json({ status: 'active', expires });
    return;
  }

  throw new HttpError(400, 'Unknown onboarding step');
});
