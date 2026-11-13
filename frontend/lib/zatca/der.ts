// A small DER (ASN.1) writer and reader, enough for ZATCA onboarding: building the certificate
// signing request, a local certificate for the demo company, and reading the certificate ZATCA
// returns (issuer, serial number, public key and the CA's signature for QR tag 9).
// Node's crypto signs and verifies but has no ASN.1 builder, so this keeps us free of npm packages.
// Server only. Never import this from a page.

export type Der = Buffer;

// BigInt() rather than 0n literals: the app compiles to an older JavaScript target
const N0 = BigInt(0);
const N7 = BigInt(7);
const N40 = BigInt(40);
const N127 = BigInt(0x7f);

const len = (n: number): Buffer => {
  if (n < 0x80) return Buffer.from([n]);
  const bytes: number[] = [];
  while (n > 0) { bytes.unshift(n & 0xff); n >>= 8; }
  return Buffer.from([0x80 | bytes.length, ...bytes]);
};

export const tlv = (tag: number, value: Buffer): Der => Buffer.concat([Buffer.from([tag]), len(value.length), value]);

export const seq = (...items: Der[]): Der => tlv(0x30, Buffer.concat(items));
export const set = (...items: Der[]): Der => tlv(0x31, Buffer.concat(items));
export const ctx = (n: number, value: Buffer, constructed = true): Der => tlv((constructed ? 0xa0 : 0x80) | n, value);
export const utf8 = (s: string): Der => tlv(0x0c, Buffer.from(s, 'utf8'));
export const printable = (s: string): Der => tlv(0x13, Buffer.from(s, 'ascii'));
export const octets = (b: Buffer): Der => tlv(0x04, b);
export const bits = (b: Buffer): Der => tlv(0x03, Buffer.concat([Buffer.from([0]), b]));
export const nul = (): Der => Buffer.from([0x05, 0x00]);
export const bool = (v: boolean): Der => Buffer.from([0x01, 0x01, v ? 0xff : 0x00]);
export const utcTime = (d: Date): Der => {
  const p = (n: number) => String(n).padStart(2, '0');
  const s = `${p(d.getUTCFullYear() % 100)}${p(d.getUTCMonth() + 1)}${p(d.getUTCDate())}${p(d.getUTCHours())}${p(d.getUTCMinutes())}${p(d.getUTCSeconds())}Z`;
  return tlv(0x17, Buffer.from(s, 'ascii'));
};

export const int = (value: number | bigint | Buffer): Der => {
  let b: Buffer;
  if (Buffer.isBuffer(value)) b = value;
  else {
    let hex = BigInt(value).toString(16);
    if (hex.length % 2) hex = `0${hex}`;
    b = Buffer.from(hex, 'hex');
  }
  let i = 0;
  while (i < b.length - 1 && b[i] === 0 && !(b[i + 1] & 0x80)) i++;
  b = b.subarray(i);
  if (b[0] & 0x80) b = Buffer.concat([Buffer.from([0]), b]);
  return tlv(0x02, b);
};

export const oid = (dotted: string): Der => {
  const parts = dotted.split('.').map((x) => BigInt(x));
  const out: number[] = [Number(parts[0] * N40 + parts[1])];
  for (const part of parts.slice(2)) {
    const chunk: number[] = [];
    let v = part;
    do { chunk.unshift(Number(v & N127)); v >>= N7; } while (v > N0);
    for (let i = 0; i < chunk.length - 1; i++) chunk[i] |= 0x80;
    out.push(...chunk);
  }
  return tlv(0x06, Buffer.from(out));
};

// ---------- Reading ----------

export type Node = { tag: number; header: number; length: number; start: number; end: number; raw: Buffer; value: Buffer; children?: Node[] };

export function parse(buf: Buffer, offset = 0): Node {
  const tag = buf[offset];
  let length = buf[offset + 1];
  let header = 2;
  if (length & 0x80) {
    const n = length & 0x7f;
    length = 0;
    for (let i = 0; i < n; i++) length = length * 256 + buf[offset + 2 + i];
    header = 2 + n;
  }
  const start = offset;
  const end = offset + header + length;
  if (end > buf.length) throw new Error('The certificate is cut short');
  const node: Node = { tag, header, length, start, end, raw: buf.subarray(start, end), value: buf.subarray(offset + header, end) };
  if (tag & 0x20) {
    node.children = [];
    let at = offset + header;
    while (at < end) {
      const child = parse(buf, at);
      node.children.push(child);
      at = child.end;
    }
  }
  return node;
}

export const oidText = (value: Buffer): string => {
  const out: bigint[] = [];
  const first = value[0];
  out.push(BigInt(Math.floor(first / 40)), BigInt(first % 40));
  let v = N0;
  for (let i = 1; i < value.length; i++) {
    v = (v << N7) | BigInt(value[i] & 0x7f);
    if (!(value[i] & 0x80)) { out.push(v); v = N0; }
  }
  return out.join('.');
};
