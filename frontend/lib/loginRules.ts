// Login rules (migration 8650): turning the database's answer into what the sign-in page does.
//
// FAIL OPEN, on purpose: if the check errors, times out or is missing, the sign-in goes ahead and the problem is
// logged. A broken check must never lock a whole company out. The trade-off is that during an outage the rules
// are not enforced; Threat watch's own sign-in alerts still run.

export type LoginDecision = 'allow' | 'alert' | 'block';

export type LoginVerdict = { decision: LoginDecision; message: string | null; failedOpen: boolean };

export const BLOCK_MESSAGE =
  'Your company does not allow sign-in from here or at this time, so you have been signed out. '
  + 'If you think this is wrong, ask your company owner to check Security > Login rules.';

const ALLOW_OPEN: LoginVerdict = { decision: 'allow', message: null, failedOpen: true };

// result: what grc.login_rules_srv_enforce returned; error: anything that went wrong calling it.
export function loginVerdict(result: unknown, error?: unknown): LoginVerdict {
  if (error) return ALLOW_OPEN;
  const decision = (result as { decision?: unknown } | null)?.decision;
  if (decision === 'block') return { decision: 'block', message: BLOCK_MESSAGE, failedOpen: false };
  if (decision === 'alert' || decision === 'allow') return { decision, message: null, failedOpen: false };
  return ALLOW_OPEN;
}

// The session id inside a Supabase access token (already verified by the caller), so the server can end it.
export function sessionIdOf(token: string): string | null {
  try {
    const sid = JSON.parse(Buffer.from(token.split('.')[1], 'base64url').toString()).session_id;
    return typeof sid === 'string' && /^[0-9a-f-]{36}$/i.test(sid) ? sid : null;
  } catch {
    return null;
  }
}

// Browser side: ask the server after a successful sign-in. Only an explicit "block" stops the person;
// a slow, failed or odd answer lets them in (fail open).
export const LOGIN_CHECK_TIMEOUT_MS = 4000;

export async function checkSignIn(email: string, token: string, fetcher: typeof fetch = fetch): Promise<LoginVerdict> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), LOGIN_CHECK_TIMEOUT_MS);
  try {
    const res = await fetcher('/api/security/login-event', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
      body: JSON.stringify({ email, success: true }),
      signal: controller.signal
    });
    if (!res.ok) return ALLOW_OPEN;
    const body = await res.json();
    return loginVerdict(body?.rules ?? null);
  } catch (err) {
    return loginVerdict(null, err);
  } finally {
    clearTimeout(timer);
  }
}
