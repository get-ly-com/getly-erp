// Server only: reads a .zip into its files using Node's built-in zlib, so no extra package is needed.
// Handles the two methods zip files use in practice (stored and deflate), via the central directory.
import { inflateRawSync } from 'zlib';

export type ZipEntry = { name: string; data: Buffer };

export class ZipError extends Error {}

const EOCD = 0x06054b50;
const CENTRAL = 0x02014b50;
const LOCAL = 0x04034b50;

export function unzip(zip: Buffer, limits = { files: 5000, bytes: 1024 * 1024 * 1024 }): ZipEntry[] {
  // The end-of-central-directory record is in the last 64 KB + 22 bytes
  let end = -1;
  for (let i = zip.length - 22; i >= Math.max(0, zip.length - 65557); i--) {
    if (zip.readUInt32LE(i) === EOCD) { end = i; break; }
  }
  if (end < 0) throw new ZipError('That file isn’t a zip file');
  const count = zip.readUInt16LE(end + 10);
  let offset = zip.readUInt32LE(end + 16);
  if (count === 0xffff || offset === 0xffffffff) throw new ZipError('Zip64 packages aren’t supported. Export the course again as a standard zip.');
  if (count > limits.files) throw new ZipError(`The package has more than ${limits.files} files`);

  const entries: ZipEntry[] = [];
  let total = 0;
  for (let n = 0; n < count; n++) {
    if (zip.readUInt32LE(offset) !== CENTRAL) throw new ZipError('The zip file is damaged');
    const flags = zip.readUInt16LE(offset + 8);
    const method = zip.readUInt16LE(offset + 10);
    const compressed = zip.readUInt32LE(offset + 20);
    const size = zip.readUInt32LE(offset + 24);
    const nameLength = zip.readUInt16LE(offset + 28);
    const extraLength = zip.readUInt16LE(offset + 30);
    const commentLength = zip.readUInt16LE(offset + 32);
    const local = zip.readUInt32LE(offset + 42);
    const rawName = zip.subarray(offset + 46, offset + 46 + nameLength);
    const name = (flags & 0x800 ? rawName.toString('utf8') : rawName.toString('latin1')).replace(/\\/g, '/');
    offset += 46 + nameLength + extraLength + commentLength;

    if (name.endsWith('/')) continue; // folder
    if (flags & 0x1) throw new ZipError('Password-protected packages can’t be imported');
    total += size;
    if (total > limits.bytes) throw new ZipError('The unzipped package is too big');

    if (zip.readUInt32LE(local) !== LOCAL) throw new ZipError('The zip file is damaged');
    const start = local + 30 + zip.readUInt16LE(local + 26) + zip.readUInt16LE(local + 28);
    const body = zip.subarray(start, start + compressed);
    let data: Buffer;
    if (method === 0) data = Buffer.from(body);
    else if (method === 8) data = inflateRawSync(body, { maxOutputLength: Math.max(size, 1) + 1024 });
    else throw new ZipError('The package uses a compression method we can’t read. Export it again as a standard zip.');
    entries.push({ name, data });
  }
  return entries;
}

// A safe relative path inside a package, or '' if the name tries to escape it
export function safePath(name: string): string {
  const parts = name.split('/').filter((p) => p && p !== '.');
  if (!parts.length || parts.some((p) => p === '..' || p.includes('\0') || p.length > 200)) return '';
  return parts.join('/');
}
