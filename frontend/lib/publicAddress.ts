// Server only. Checks that an address the server is about to call is a public https host, so a
// company's own settings can never point our server at something inside our network.
import { lookup } from 'dns/promises';
import { isIP } from 'net';
import { RouteError } from './serverDb';

const privateV4 = (ip: string) => {
  const [a, b] = ip.split('.').map(Number);
  return a === 10 || a === 127 || a === 0 || (a === 169 && b === 254) || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 100 && b >= 64 && b <= 127) || a >= 224;
};
const privateV6 = (ip: string) => {
  const x = ip.toLowerCase();
  return x === '::1' || x === '::' || x.startsWith('fc') || x.startsWith('fd') || x.startsWith('fe80') || x.startsWith('::ffff:') || x.startsWith('64:ff9b:');
};

// Resolves the host, refuses private, loopback and link-local addresses, and gives back the address to connect to.
// Connect to that address, not to the name again: a second lookup could answer differently.
export async function publicHost(name: string): Promise<{ address: string; family: number }> {
  const host = name.replace(/^\[|\]$/g, '');
  const addresses = isIP(host) ? [{ address: host, family: isIP(host) }] : await lookup(host, { all: true }).catch(() => []);
  if (!addresses.length) throw Object.assign(new RouteError(`Couldn’t find ${host}`), { code: 'ENOTFOUND' });
  if (addresses.some((a) => (a.family === 4 ? privateV4(a.address) : privateV6(a.address)))) throw new RouteError('That address isn’t on the public internet');
  return addresses[0];
}

export async function assertPublic(url: URL) {
  if (url.protocol !== 'https:') throw new RouteError('Only https addresses can be read');
  await publicHost(url.hostname);
}

// The same check for an address held as text; gives the address back when it is fine
export async function publicUrl(raw: string): Promise<string> {
  let url: URL;
  try { url = new URL(raw); } catch { throw new RouteError('That address isn’t valid'); }
  await assertPublic(url);
  return url.toString();
}
