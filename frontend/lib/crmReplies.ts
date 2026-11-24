// Server only. Looks in a connected Gmail or Outlook mailbox for replies to CRM emails (migration 872).
// It only reads who a message is from, when it arrived and its subject, and only from the addresses we
// emailed in the last 30 days. It needs a read scope (gmail.readonly, or Mail.Read / Mail.ReadBasic);
// the connectors are send-only today, so callers check can_read first.

export type Awaiting = { id: string; to: string; subject: string; sent_at: string };
export type Found = { email_id: string; external_id: string; at: string; subject: string };
type Message = { id: string; from: string; at: number; subject: string };

const MAX_ADDRESSES = 25;
const MAX_MESSAGES = 60;

const addressOf = (value: string) => {
  const inside = /<([^<>\s]+@[^<>\s]+)>/.exec(value || '');
  return (inside ? inside[1] : String(value || '').trim()).toLowerCase();
};

async function getJson(url: string, token: string, what: string) {
  const response = await fetch(url, { headers: { Authorization: `Bearer ${token}`, Accept: 'application/json' }, signal: AbortSignal.timeout(15000) });
  const body: any = await response.json().catch(() => null);
  if (!response.ok) {
    const reason = body?.error?.message || body?.error_description || body?.error || response.statusText;
    throw new Error(`${what} said: ${typeof reason === 'string' ? reason : 'no'}`.slice(0, 300));
  }
  return body;
}

async function gmailMessages(token: string, addresses: string[], after: number): Promise<Message[]> {
  const q = `from:(${addresses.join(' OR ')}) after:${Math.floor(after / 1000)} -in:sent -in:chats`;
  const list = await getJson(`https://gmail.googleapis.com/gmail/v1/users/me/messages?maxResults=${MAX_MESSAGES}&q=${encodeURIComponent(q)}`, token, 'Gmail');
  const ids: string[] = (list.messages || []).map((m: any) => m.id).slice(0, MAX_MESSAGES);
  const out: Message[] = [];
  for (const id of ids) {
    const m = await getJson(`https://gmail.googleapis.com/gmail/v1/users/me/messages/${encodeURIComponent(id)}?format=metadata&metadataHeaders=From&metadataHeaders=Subject`, token, 'Gmail');
    const headers: any[] = m.payload?.headers || [];
    const header = (name: string) => String(headers.find((h) => String(h.name).toLowerCase() === name)?.value || '');
    out.push({ id: `gmail:${m.id}`, from: addressOf(header('from')), at: Number(m.internalDate) || 0, subject: header('subject') });
  }
  return out;
}

async function outlookMessages(token: string, addresses: string[], after: number): Promise<Message[]> {
  const since = new Date(after).toISOString();
  const out: Message[] = [];
  for (const address of addresses) {
    const filter = `from/emailAddress/address eq '${address.replace(/'/g, "''")}' and receivedDateTime ge ${since}`;
    const r = await getJson(`https://graph.microsoft.com/v1.0/me/messages?$top=25&$select=id,subject,from,receivedDateTime&$filter=${encodeURIComponent(filter)}`, token, 'Outlook');
    for (const m of r.value || []) {
      out.push({ id: `outlook:${m.id}`, from: addressOf(m.from?.emailAddress?.address || ''), at: Date.parse(m.receivedDateTime) || 0, subject: String(m.subject || '') });
    }
    if (out.length >= MAX_MESSAGES) break;
  }
  return out;
}

// A message from an address we emailed, after we emailed it, is a reply to the latest email sent to
// that address before the message arrived.
export function matchReplies(emails: Awaiting[], messages: Message[]): Found[] {
  const found = new Map<string, Found>();
  const sorted = [...messages].sort((a, b) => a.at - b.at);
  for (const m of sorted) {
    const candidates = emails
      .filter((e) => e.to.toLowerCase() === m.from && Date.parse(e.sent_at) < m.at && !found.has(e.id))
      .sort((a, b) => Date.parse(b.sent_at) - Date.parse(a.sent_at));
    const hit = candidates[0];
    if (hit) found.set(hit.id, { email_id: hit.id, external_id: m.id.slice(0, 300), at: new Date(m.at).toISOString(), subject: m.subject.slice(0, 200) });
  }
  return Array.from(found.values());
}

export async function findReplies(provider: 'gmail' | 'outlook', token: string, emails: Awaiting[]): Promise<Found[]> {
  if (!emails.length) return [];
  const addresses = Array.from(new Set(emails.map((e) => e.to.toLowerCase()))).filter((a) => /^[^\s@<>()'"]+@[^\s@<>()'"]+$/.test(a)).slice(0, MAX_ADDRESSES);
  if (!addresses.length) return [];
  const after = Math.min(...emails.map((e) => Date.parse(e.sent_at)).filter(Number.isFinite));
  const messages = provider === 'gmail' ? await gmailMessages(token, addresses, after) : await outlookMessages(token, addresses, after);
  return matchReplies(emails, messages);
}

// For the background check, which has the saved tokens but no signed-in person
export async function freshToken(provider: 'gmail' | 'outlook', tokens: any, expiresAt: string | null, scopes: string | null) {
  const fresh = expiresAt && new Date(expiresAt).getTime() > Date.now() + 60000;
  if (fresh || !tokens?.refresh_token) return { token: String(tokens?.access_token || ''), refreshed: null as null | { tokens: any; expires_at: string } };
  const google = provider === 'gmail';
  const url = google ? 'https://oauth2.googleapis.com/token' : `https://login.microsoftonline.com/${process.env.MICROSOFT_TENANT || 'common'}/oauth2/v2.0/token`;
  const body: Record<string, string> = google
    ? { client_id: process.env.GOOGLE_CLIENT_ID || '', client_secret: process.env.GOOGLE_CLIENT_SECRET || '', refresh_token: tokens.refresh_token, grant_type: 'refresh_token' }
    : { client_id: process.env.MICROSOFT_CLIENT_ID || '', client_secret: process.env.MICROSOFT_CLIENT_SECRET || '', refresh_token: tokens.refresh_token, grant_type: 'refresh_token', scope: scopes || '' };
  const response = await fetch(url, {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: new URLSearchParams(body).toString(), signal: AbortSignal.timeout(15000)
  });
  const t: any = await response.json().catch(() => null);
  if (!response.ok || !t?.access_token) throw new Error(`${google ? 'Google' : 'Microsoft'} would not refresh the sign-in. Reconnect the mailbox.`);
  const merged = { ...tokens, ...t, refresh_token: t.refresh_token || tokens.refresh_token };
  return { token: String(t.access_token), refreshed: { tokens: merged, expires_at: new Date(Date.now() + Number(t.expires_in || 3600) * 1000).toISOString() } };
}
