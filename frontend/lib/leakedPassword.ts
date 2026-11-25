// Leaked-password check, done in the browser before a password is saved.
// Only the first 5 characters of the password's SHA-1 hash go to Have I Been Pwned (k-anonymity):
// the password and its full hash never leave the device. If the service can't be reached, the
// password is allowed, so an outage never stops anyone signing up or resetting.

export const LEAKED_PASSWORD_MESSAGE =
  'This password has appeared in a data breach, so attackers try it first. Please choose a different one.';

export async function sha1Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-1', new TextEncoder().encode(text));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('').toUpperCase();
}

// How many breaches the hash suffix appears in, from a range response ("SUFFIX:COUNT" per line).
// Padding lines (count 0) are ignored.
export function breachCount(rangeBody: string, suffix: string): number {
  const want = suffix.toUpperCase();
  for (const line of rangeBody.split(/\r?\n/)) {
    const [s, c] = line.trim().split(':');
    if (s && s.toUpperCase() === want) return Number(c) || 0;
  }
  return 0;
}

// True when the password is known to be leaked. False when it isn't, or when we couldn't check.
export async function isLeakedPassword(password: string, fetcher: typeof fetch = fetch): Promise<boolean> {
  try {
    const hash = await sha1Hex(password);
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 4000);
    try {
      const res = await fetcher(`https://api.pwnedpasswords.com/range/${hash.slice(0, 5)}`, {
        headers: { 'Add-Padding': 'true' },
        signal: controller.signal,
      });
      if (!res.ok) return false;
      return breachCount(await res.text(), hash.slice(5)) > 0;
    } finally {
      clearTimeout(timer);
    }
  } catch {
    return false;
  }
}
