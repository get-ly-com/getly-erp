import { createHash, createSign, createVerify, X509Certificate } from 'crypto';
import { El, el, serialize } from '@/lib/zatca/xml';

// XML signatures (XMLDSig, enveloped) the way the Brazilian schemas ask for them: NF-e and NFC-e
// 4.00, their events (cancellation, correction letter) and the national NFS-e DPS.
// Sources: Manual de Orientação do Contribuinte (MOC) 7.0 section 4.4 "Padrão de assinatura
// digital", schema xmldsig-core-schema_v1.01.xsd (fixed algorithm values), and the national NFS-e
// "Guia do contribuinte" (same XMLDSig profile).
// - one Reference, to the Id of the signed element (infNFe, infEvento, infDPS, infPedReg)
// - transforms: enveloped-signature, then Canonical XML 1.0 (2001-03-15, without comments)
// - RSA with SHA-1 for NF-e (the xsd fixes these values); SHA-256 allowed where the schema allows it
// - KeyInfo has only the signing certificate
//
// Why no XML library: we write the XML ourselves with no whitespace between elements, attributes
// in canonical order and text escaped the C14N way (lib/zatca/xml.ts). The canonical form of the
// signed element is then its own serialisation with the inherited default namespace declared on it,
// which is exactly what Canonical XML 1.0 produces for a document subset. Server only.

export const NS_DSIG = 'http://www.w3.org/2000/09/xmldsig#';
const C14N = 'http://www.w3.org/TR/2001/REC-xml-c14n-20010315';
const ENVELOPED = 'http://www.w3.org/2000/09/xmldsig#enveloped-signature';
const ALG = {
  sha1: { sig: 'http://www.w3.org/2000/09/xmldsig#rsa-sha1', digest: 'http://www.w3.org/2000/09/xmldsig#sha1', node: 'RSA-SHA1' },
  sha256: { sig: 'http://www.w3.org/2001/04/xmldsig-more#rsa-sha256', digest: 'http://www.w3.org/2001/04/xmlenc#sha256', node: 'RSA-SHA256' }
} as const;
export type DigestAlg = keyof typeof ALG;

export type Signer = { keyPem: string; certPem: string };

const certBody = (pem: string) => pem.replace(/-----(BEGIN|END) CERTIFICATE-----/g, '').replace(/\s+/g, '');

// The canonical text of an element that sits in the default namespace `ns`
export const canonical = (node: El, ns: string) => serialize({ ...node, attrs: { xmlns: ns, ...(node.attrs || {}) } });

function signedInfo(id: string, digest: string, alg: DigestAlg): El {
  const a = ALG[alg];
  return el('SignedInfo', null,
    el('CanonicalizationMethod', { Algorithm: C14N }),
    el('SignatureMethod', { Algorithm: a.sig }),
    el('Reference', { URI: `#${id}` },
      el('Transforms', null, el('Transform', { Algorithm: ENVELOPED }), el('Transform', { Algorithm: C14N })),
      el('DigestMethod', { Algorithm: a.digest }),
      el('DigestValue', null, digest)));
}

// Signs `node` (which must carry an Id attribute) and returns the <Signature> element to put next to it
export function signElement(node: El, ns: string, signer: Signer, alg: DigestAlg = 'sha1'): { signature: El; digest: string } {
  const id = node.attrs?.Id;
  if (!id) throw new Error('The signed element needs an Id');
  const digest = createHash(alg).update(canonical(node, ns), 'utf8').digest('base64');
  const si = signedInfo(id, digest, alg);
  const value = createSign(ALG[alg].node).update(canonical(si, NS_DSIG), 'utf8').sign(signer.keyPem, 'base64');
  const signature = el('Signature', { xmlns: NS_DSIG }, si,
    el('SignatureValue', null, value),
    el('KeyInfo', null, el('X509Data', null, el('X509Certificate', null, certBody(signer.certPem)))));
  return { signature, digest };
}

// Checks a signature we made (used by the tests and before sending): digest and RSA value
export function verifyElement(node: El, ns: string, signature: El): { ok: boolean; reason?: string } {
  const find = (e: El, name: string): El | null => {
    if (e.name === name) return e;
    for (const c of e.children || []) if (typeof c !== 'string') { const f = find(c, name); if (f) return f; }
    return null;
  };
  const txt = (e: El | null) => (e?.children || []).filter((c) => typeof c === 'string').join('');
  const si = find(signature, 'SignedInfo')!;
  const alg: DigestAlg = find(si, 'DigestMethod')?.attrs?.Algorithm === ALG.sha256.digest ? 'sha256' : 'sha1';
  const digest = createHash(alg).update(canonical(node, ns), 'utf8').digest('base64');
  if (digest !== txt(find(si, 'DigestValue'))) return { ok: false, reason: 'digest' };
  const cert = new X509Certificate(Buffer.from(txt(find(signature, 'X509Certificate')), 'base64'));
  const ok = createVerify(ALG[alg].node).update(canonical({ ...si, attrs: { ...(si.attrs || {}) } }, NS_DSIG), 'utf8')
    .verify(cert.publicKey, txt(find(signature, 'SignatureValue')), 'base64');
  return ok ? { ok } : { ok, reason: 'signature' };
}
