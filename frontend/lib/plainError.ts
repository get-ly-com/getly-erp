// Turns stored provider replies ("The email service answered 403: {json}")
// into one plain sentence, so people never see raw JSON or status codes.
export function plainError(raw?: string | null): string {
  if (!raw) return '';
  const text = String(raw);
  const m = text.match(/^The (\w+) service answered (\d{3})(?::\s*([\s\S]*))?$/);
  if (!m) return text.length > 200 ? `${text.slice(0, 200)}…` : text;
  const [, service, code, body = ''] = m;
  let detail = '';
  try { const j = JSON.parse(body); detail = j?.message || j?.error?.message || j?.error || ''; } catch { detail = ''; }
  if (/domain is not verified/i.test(detail)) return `Not sent: the ${service} sender isn’t set up yet. Nothing went out, and it will send once it is.`;
  const n = Number(code);
  if (n === 401 || n === 403) return `Not sent: the ${service} service refused the request. Check the connection settings.`;
  if (n === 429) return `Not sent yet: the ${service} service asked us to slow down. It will try again.`;
  if (n >= 500) return `Not sent: the ${service} service was down. It will try again.`;
  return `Not sent: the ${service} service turned it down${detail ? ` (${String(detail).replace(/\.$/, '')})` : ''}.`;
}
