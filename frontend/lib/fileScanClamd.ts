// File scanning (migration 8680): optional ClamAV engine. Talks to a clamd daemon WE run (never a third-party
// service) with the INSTREAM command, so file bytes only travel between our own servers.
//
// Not deployed. To turn it on later:
//   1. Run the official image (clamav/clamav) as a private service, e.g. one more Railway service with a
//      volume for its signature database, reachable only on the private network, port 3310.
//   2. Set FILE_SCAN_CLAMD_HOST (and FILE_SCAN_CLAMD_PORT if not 3310) on the app that runs
//      /api/security/file-scan. Leave unset and only the built-in checks run.
//   3. Keep StreamMaxLength in clamd.conf at least as large as the biggest bucket limit (security.file_scan_buckets).
// clamd errors or timeouts make the scan 'error': the file stays pending and is tried again, never let through.
import { Socket, connect } from 'net';
import type { Finding, ScanEngine } from './fileScan';

const CHUNK = 64 * 1024;

export type ClamdOptions = { host: string; port?: number; timeoutMs?: number };

// One INSTREAM round trip. Resolves with clamd's reply line, e.g. "stream: OK" or "stream: Eicar-Signature FOUND".
export function clamdInstream(bytes: Buffer, { host, port = 3310, timeoutMs = 30000 }: ClamdOptions): Promise<string> {
  return new Promise((resolve, reject) => {
    const socket: Socket = connect({ host, port });
    const parts: Buffer[] = [];
    const fail = (err: Error) => { socket.destroy(); reject(err); };
    socket.setTimeout(timeoutMs, () => fail(new Error('clamd timed out')));
    socket.on('error', fail);
    socket.on('data', (d) => parts.push(d));
    socket.on('end', () => resolve(Buffer.concat(parts).toString('utf8').replace(/\0/g, '').trim()));
    socket.on('connect', () => {
      socket.write('zINSTREAM\0');
      for (let i = 0; i < bytes.length; i += CHUNK) {
        const piece = bytes.subarray(i, i + CHUNK);
        const size = Buffer.alloc(4);
        size.writeUInt32BE(piece.length);
        socket.write(size);
        socket.write(piece);
      }
      socket.end(Buffer.alloc(4)); // zero length: end of stream
    });
  });
}

// Reply line -> findings. Anything that is neither OK nor FOUND is an error (the file stays pending).
export function clamdFindings(reply: string): Finding[] {
  if (/:\s*OK$/.test(reply)) return [];
  const found = /:\s*(.+)\s+FOUND$/.exec(reply);
  if (found) return [{ code: 'antivirus', reason: `The virus scanner recognised it as ${found[1].slice(0, 120)}.`, block: true }];
  throw new Error(`clamd: ${reply.slice(0, 150) || 'no answer'}`);
}

export function clamdEngine(options: ClamdOptions): ScanEngine {
  return { name: 'clamav', scan: async (input) => clamdFindings(await clamdInstream(input.bytes, options)) };
}
