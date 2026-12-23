// Server only: asks Cloudflare whether a Turnstile answer is real. Any doubt counts as "no".
const VERIFY = 'https://challenges.cloudflare.com/turnstile/v0/siteverify';

export async function isHuman(secret: string, answer: unknown, ip: string, ask: typeof fetch = fetch): Promise<boolean> {
  if (!secret || typeof answer !== 'string' || !answer || answer.length > 2048) return false;
  try {
    const res = await ask(VERIFY, { method: 'POST', body: new URLSearchParams({ secret, response: answer, ...(ip ? { remoteip: ip } : {}) }), signal: AbortSignal.timeout(8000) });
    const result = await res.json();
    return res.ok && result?.success === true;
  } catch {
    return false;
  }
}
