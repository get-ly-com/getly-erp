// Server only. Fetches recent sent and received messages from a connected Gmail or Outlook mailbox for the
// CRM email auto-log (migration 8450). It reads headers (from, to, cc, subject, date) and the provider's short
// preview text only, never the full body. Matching against contacts, the never-log list and dedupe happen in
// the database (crm.email_sync_apply). Needs a read scope; callers check can_read first.

export type SyncMessage = {
  id: string; direction: 'in' | 'out'; from: string; to: string[]; at: string; subject: string; snippet: string;
};

const MAX_MESSAGES = 50;
const PARALLEL = 10;
const SNIPPET_CHARS = 300;
const ADDRESS = /[^\s<>"',;()]+@[^\s<>"',;()]+/g;

const addressesIn = (value: string) => Array.from(new Set((String(value || '').match(ADDRESS) || []).map((a) => a.toLowerCase())));

const decode = (text: string) => String(text || '')
  .replace(/&#(\d+);/g, (_, n) => String.fromCharCode(Number(n)))
  .replace(/&quot;/g, '"').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&')
  .replace(/\s+/g, ' ').trim().slice(0, SNIPPET_CHARS);

async function getJson(url: string, token: string, what: string) {
  const response = await fetch(url, { headers: { Authorization: `Bearer ${token}`, Accept: 'application/json' }, signal: AbortSignal.timeout(15000) });
  const body: any = await response.json().catch(() => null);
  if (!response.ok) {
    const reason = body?.error?.message || body?.error_description || body?.error || response.statusText;
    throw new Error(`${what} said: ${typeof reason === 'string' ? reason : 'no'}`.slice(0, 300));
  }
  return body;
}

async function inBatches<T, R>(items: T[], work: (item: T) => Promise<R>): Promise<R[]> {
  const out: R[] = [];
  for (let i = 0; i < items.length; i += PARALLEL) out.push(...await Promise.all(items.slice(i, i + PARALLEL).map(work)));
  return out;
}

async function gmailRecent(token: string, mailbox: string, since: number): Promise<SyncMessage[]> {
  const q = `after:${Math.floor(since / 1000)} -in:chats -in:drafts -in:spam -in:trash`;
  const list = await getJson(`https://gmail.googleapis.com/gmail/v1/users/me/messages?maxResults=${MAX_MESSAGES}&q=${encodeURIComponent(q)}`, token, 'Gmail');
  const ids: string[] = (list.messages || []).map((m: any) => String(m.id)).slice(0, MAX_MESSAGES);
  const fields = ['From', 'To', 'Cc', 'Subject'].map((h) => `metadataHeaders=${h}`).join('&');
  return inBatches(ids, async (id) => {
    const m = await getJson(`https://gmail.googleapis.com/gmail/v1/users/me/messages/${encodeURIComponent(id)}?format=metadata&${fields}`, token, 'Gmail');
    const headers: any[] = m.payload?.headers || [];
    const header = (name: string) => headers.filter((h) => String(h.name).toLowerCase() === name).map((h) => String(h.value || '')).join(', ');
    const from = addressesIn(header('from'))[0] || '';
    const sent = (m.labelIds || []).includes('SENT') || (!!mailbox && from === mailbox);
    return {
      id: `gmail:${m.id}`, direction: sent ? 'out' : 'in', from,
      to: addressesIn(`${header('to')}, ${header('cc')}`),
      at: new Date(Number(m.internalDate) || Date.now()).toISOString(),
      subject: String(header('subject')).slice(0, 200), snippet: decode(m.snippet)
    } as SyncMessage;
  });
}

async function outlookRecent(token: string, mailbox: string, since: number, scopes: string): Promise<SyncMessage[]> {
  // Mail.ReadBasic can't see bodyPreview, so only ask for it with full read access
  const preview = /(^|[ /])Mail\.(Read|ReadWrite)([ ]|$)/i.test(scopes || '');
  const select = ['id', 'subject', 'from', 'toRecipients', 'ccRecipients', 'receivedDateTime', 'isDraft', ...(preview ? ['bodyPreview'] : [])].join(',');
  const filter = `receivedDateTime ge ${new Date(since).toISOString()}`;
  const r = await getJson(`https://graph.microsoft.com/v1.0/me/messages?$top=${MAX_MESSAGES}&$orderby=receivedDateTime desc&$select=${select}&$filter=${encodeURIComponent(filter)}`, token, 'Outlook');
  const out: SyncMessage[] = [];
  for (const m of r.value || []) {
    if (m.isDraft) continue;
    const from = String(m.from?.emailAddress?.address || '').toLowerCase();
    const to = [...(m.toRecipients || []), ...(m.ccRecipients || [])].map((x: any) => String(x?.emailAddress?.address || '').toLowerCase()).filter(Boolean);
    out.push({
      id: `outlook:${m.id}`, direction: mailbox && from === mailbox ? 'out' : 'in', from, to: Array.from(new Set(to)),
      at: new Date(Date.parse(m.receivedDateTime) || Date.now()).toISOString(),
      subject: String(m.subject || '').slice(0, 200), snippet: decode(m.bodyPreview || '')
    });
  }
  return out;
}

// Recent messages since a point in time, oldest first. "until" is the newest message time seen, which becomes
// the next run's starting point (only after a clean run).
export async function fetchRecent(provider: 'gmail' | 'outlook', token: string, mailbox: string, since: string | null, scopes: string | null) {
  const start = Math.max(Date.parse(since || '') || Date.now() - 7 * 86400000, Date.now() - 30 * 86400000);
  const own = String(mailbox || '').toLowerCase();
  const messages = provider === 'gmail' ? await gmailRecent(token, own, start) : await outlookRecent(token, own, start, scopes || '');
  messages.sort((a, b) => Date.parse(a.at) - Date.parse(b.at));
  // A full page means there may be more; move the cursor only as far as what we saw
  const until = messages.length >= MAX_MESSAGES ? messages[messages.length - 1].at : new Date().toISOString();
  return { messages, until };
}
