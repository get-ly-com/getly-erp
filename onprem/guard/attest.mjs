// Ask the CPU for a signed SEV-SNP attestation report through Linux configfs-tsm (kernel 6.7+).
// The 64 bytes we pass in come back inside the AMD-signed report, tying it to one check-in.
import fs from 'node:fs';
import path from 'node:path';
import { randomBytes } from 'node:crypto';

const TSM = '/sys/kernel/config/tsm/report';

export const cvmAvailable = () => fs.existsSync(TSM);

export function snpReport(reportData) {
  if (reportData.length !== 64) throw new Error('Report data must be 64 bytes');
  if (!cvmAvailable()) throw new Error('No confidential-computing interface (/sys/kernel/config/tsm/report). Is this an SEV-SNP VM on Linux 6.7+?');
  const dir = path.join(TSM, `getly-${randomBytes(6).toString('hex')}`);
  fs.mkdirSync(dir);
  try {
    const provider = fs.readFileSync(path.join(dir, 'provider'), 'utf8').trim();
    if (provider !== 'sev_guest') throw new Error(`Confidential VM type "${provider}" is not supported yet (need AMD SEV-SNP)`);
    try { fs.writeFileSync(path.join(dir, 'privlevel'), '0'); } catch {}
    fs.writeFileSync(path.join(dir, 'inblob'), reportData);
    const report = fs.readFileSync(path.join(dir, 'outblob'));
    let aux = null;
    try { const a = fs.readFileSync(path.join(dir, 'auxblob')); if (a.length) aux = a; } catch {}
    return { provider, report, aux };
  } finally {
    try { fs.rmdirSync(dir); } catch {}
  }
}
