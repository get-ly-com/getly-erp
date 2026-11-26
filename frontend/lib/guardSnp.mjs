// AMD SEV-SNP attestation report: parse and verify (AMD SEV-SNP ABI spec, ATTESTATION_REPORT, 0x4A0 bytes).
// A report is signed by the chip's VCEK, which AMD signs with the ASK, which the pinned ARK signs.
import { X509Certificate, verify as cryptoVerify } from 'node:crypto';

export const REPORT_LEN = 0x4a0;
const SIGNED_LEN = 0x2a0;
const POLICY_MIGRATE_MA = 1n << 18n;
const POLICY_DEBUG = 1n << 19n;

const hex = (b) => Buffer.from(b).toString('hex');

export function parseReport(buf) {
  const b = Buffer.from(buf);
  if (b.length < REPORT_LEN) throw new Error(`Report is ${b.length} bytes, expected ${REPORT_LEN}`);
  const tcb = (off) => b.subarray(off, off + 8);
  return {
    version: b.readUInt32LE(0x00),
    guestSvn: b.readUInt32LE(0x04),
    policy: b.readBigUInt64LE(0x08),
    vmpl: b.readUInt32LE(0x30),
    sigAlgo: b.readUInt32LE(0x34),
    platformInfo: b.readBigUInt64LE(0x40),
    signingKey: (b.readUInt32LE(0x48) >> 2) & 0x7,
    reportData: hex(b.subarray(0x50, 0x90)),
    measurement: hex(b.subarray(0x90, 0xc0)),
    hostData: hex(b.subarray(0xc0, 0xe0)),
    idKeyDigest: hex(b.subarray(0xe0, 0x110)),
    reportedTcb: tcb(0x180),
    cpuid: b.readUInt32LE(0x00) >= 3 ? { family: b[0x188], model: b[0x189], stepping: b[0x18a] } : null,
    chipId: b.subarray(0x1a0, 0x1e0),
    signed: b.subarray(0, SIGNED_LEN),
    r: b.subarray(0x2a0, 0x2a0 + 72),
    s: b.subarray(0x2e8, 0x2e8 + 72)
  };
}

// Which AMD product line made the report. Older reports (v2) carry no CPU id, so callers try each line.
export function productsFor(rep) {
  if (!rep.cpuid) return ['Milan', 'Genoa'];
  const { family, model } = rep.cpuid;
  if (family === 0x1a) return ['Turin'];
  if (family === 0x19) return model < 0x10 ? ['Milan'] : ['Genoa'];
  return ['Milan', 'Genoa', 'Turin'];
}

export function tcbParts(product, t) {
  return product === 'Turin'
    ? { fmcSPL: t[0], blSPL: t[1], teeSPL: t[2], snpSPL: t[3], ucodeSPL: t[7] }
    : { blSPL: t[0], teeSPL: t[1], snpSPL: t[6], ucodeSPL: t[7] };
}

export function vcekUrl(product, rep) {
  const hwid = product === 'Turin' ? hex(rep.chipId.subarray(0, 8)) : hex(rep.chipId);
  const q = new URLSearchParams(Object.entries(tcbParts(product, rep.reportedTcb)).map(([k, v]) => [k, String(v)]));
  return `https://kdsintf.amd.com/vcek/v1/${product}/${hwid}?${q}`;
}

// AMD stores r and s as 72-byte little-endian fields; P-384 needs 48-byte big-endian values
const be48 = (le72) => Buffer.from(le72.subarray(0, 48)).reverse();

// signerPem is the AMD certificate that signs this kind of key: ASK for chip keys (VCEK), ASVK for cloud keys (VLEK)
export function checkChain(keyDer, signerPem, arkPem, now = new Date()) {
  const ark = new X509Certificate(arkPem);
  const signer = new X509Certificate(signerPem);
  const key = new X509Certificate(keyDer);
  if (!ark.verify(ark.publicKey)) return 'AMD root certificate is not self-signed';
  if (!signer.verify(ark.publicKey)) return 'AMD signing certificate is not signed by the AMD root';
  if (!key.verify(signer.publicKey)) return 'Report key certificate is not signed by AMD';
  if (now < new Date(key.validFrom) || now > new Date(key.validTo)) return 'Report key certificate is outside its validity dates';
  return null;
}

// Certificate table that comes with an extended report: { guid, offset, length } entries, ended by an all-zero entry
const VLEK_GUID = 'a8074bc2-a25a-483e-aae6-39c045a0b8a1';
const guidOf = (e) => [Buffer.from(e.subarray(0, 4)).reverse(), Buffer.from(e.subarray(4, 6)).reverse(), Buffer.from(e.subarray(6, 8)).reverse(), e.subarray(8, 10), e.subarray(10, 16)].map(hex).join('-');
export function certFromTable(aux, guid) {
  if (!aux) return null;
  const t = Buffer.from(aux);
  for (let off = 0; off + 24 <= t.length; off += 24) {
    const e = t.subarray(off, off + 24);
    if (e.every((x) => x === 0)) break;
    const at = e.readUInt32LE(16), len = e.readUInt32LE(20);
    if (guidOf(e) === guid && at + len <= t.length) return t.subarray(at, at + len);
  }
  return null;
}

export function signatureOk(rep, keyDer) {
  if (rep.sigAlgo !== 1) return false;
  const cert = new X509Certificate(keyDer);
  return cryptoVerify('sha384', rep.signed, { key: cert.publicKey, dsaEncoding: 'ieee-p1363' }, Buffer.concat([be48(rep.r), be48(rep.s)]));
}

// Full check. getVcek(url) returns the chip certificate (DER) for a URL, from cache or AMD's key service.
// aux is the certificate table from an extended report; cloud VMs signed with a VLEK (AWS) carry their key there.
// expectReportData is the 64-byte value (hex) the box was told to put in the report for this check-in.
export async function verifyReport(reportBuf, { chains, getVcek, expectReportData, aux = null, allowedVmpls = [0], now = new Date() }) {
  let rep;
  try { rep = parseReport(reportBuf); } catch (err) { return { ok: false, reason: err.message }; }
  const summary = { measurement: rep.measurement, chip_id: hex(rep.chipId).slice(0, 32), vmpl: rep.vmpl, version: rep.version,
    policy: '0x' + rep.policy.toString(16), host_data: rep.hostData, tcb: hex(rep.reportedTcb) };
  const fail = (reason) => ({ ok: false, reason, ...summary });

  if (rep.version < 2) return fail('Report version too old');
  if (rep.signingKey > 1) return fail('Report is signed by an unknown key type');
  if (rep.policy & POLICY_DEBUG) return fail('VM was started in debug mode: the host can read its memory');
  if (rep.policy & POLICY_MIGRATE_MA) return fail('VM allows a migration agent: its memory can be exported');
  if (!allowedVmpls.includes(rep.vmpl)) return fail(`Report came from privilege level ${rep.vmpl}`);
  if (expectReportData && rep.reportData !== expectReportData.toLowerCase()) return fail('Report was not made for this check-in');
  if (rep.signingKey === 1) {
    const vlek = certFromTable(aux, VLEK_GUID);
    if (!vlek) return fail('Cloud-signed (VLEK) report came without its certificate');
    let lastErr = 'No AMD product line matched this report';
    for (const product of productsFor(rep)) {
      const chain = chains[product];
      if (!chain?.asvk) continue;
      const err = checkChain(vlek, chain.asvk, chain.ark, now);
      if (err) { lastErr = err; continue; }
      if (!signatureOk(rep, vlek)) return fail('Report signature does not match the cloud key certificate');
      return { ok: true, product, signer: 'VLEK', ...summary };
    }
    return fail(lastErr);
  }

  if (rep.chipId.every((x) => x === 0)) return fail('Chip id is hidden and no cloud key came with the report');
  for (const product of productsFor(rep)) {
    const chain = chains[product];
    if (!chain) continue;
    let der;
    try { der = await getVcek(vcekUrl(product, rep)); } catch { continue; }
    if (!der) continue;
    const chainErr = checkChain(der, chain.ask, chain.ark, now);
    if (chainErr) return fail(chainErr);
    if (!signatureOk(rep, der)) return fail('Report signature does not match the chip certificate');
    return { ok: true, product, signer: 'VCEK', ...summary };
  }
  return fail('Could not get a chip certificate from AMD for this report');
}
