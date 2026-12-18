// One inbox for every channel (migration 8451). The list and the contact panel come from crm.inbox_list and
// crm.inbox_contact. Threads, replies, assigning and status changes go through each channel's EXISTING path:
//   chat / whatsapp  chat-service /api/chatbot/conversations/:id (+ /reply, /assign, /status, /read)
//   email            chat.email_thread, chat.email_reply, chat.email_thread_update (migration 802)
//   social           /api/social/reply when the account is connected, else social.inbox_update (saves the reply to paste)
//   wa_campaign / sms_campaign  read only (crm.inbox_thread): campaign sends, nothing to answer
import { api, isUuid } from '@/lib/api';
import { rpc } from '@/lib/db';
import { socialApi } from '@/lib/socialApi';

export type Channel = 'chat' | 'whatsapp' | 'email' | 'social' | 'wa_campaign' | 'sms_campaign';
export type Status = 'open' | 'pending' | 'closed';
export type Assigned = 'all' | 'me' | 'unassigned';

export type InboxRow = {
  id: string; channel: Channel; subject: string | null; preview: string | null; customer_name: string | null;
  address: string | null; status: Status; assignee: string | null; assignee_name: string | null; unread: number;
  last_at: string | null; contact_id: string | null; can_reply: boolean;
};
export type TeamMember = { id: string; name: string };
export type InboxPage = { me: string; rows: InboxRow[]; has_more: boolean; unread: Partial<Record<Channel, number>>; team: TeamMember[] };
export type Filters = { channel: Channel | ''; status: Status | ''; assigned: Assigned; search: string };

export type Message = { key: string; from: 'customer' | 'staff' | 'note' | 'system'; name?: string | null; body: string; at: string | null; note?: string | null };
export type Thread = { messages: Message[]; canReply: boolean; replyHint: string; statuses: Status[]; link?: string | null };

export type ContactMatch = {
  matched: boolean; via?: 'link' | 'email' | 'phone'; address?: string | null; is_email?: boolean; phone?: string | null;
  contact?: { id: string; name: string; email: string | null; phone: string | null; job_title: string | null; company: { id: string; name: string } | null };
  deals?: { id: string; title: string; value: number | null; stage: string | null; expected_close: string | null }[];
  last_activity?: { id: string; kind: string; subject: string; at: string } | null;
};

export const CHANNELS: Record<Channel, { label: string; icon: string; readOnly: boolean }> = {
  chat: { label: 'Website chat', icon: 'chat', readOnly: false },
  whatsapp: { label: 'WhatsApp', icon: 'discuss', readOnly: false },
  email: { label: 'Email', icon: 'inbox', readOnly: false },
  social: { label: 'Social', icon: 'social', readOnly: false },
  wa_campaign: { label: 'WhatsApp campaign', icon: 'discuss', readOnly: true },
  sms_campaign: { label: 'SMS campaign', icon: 'mic', readOnly: true }
};
export const STATUS_LABEL: Record<Status, string> = { open: 'Open', pending: 'Waiting', closed: 'Closed' };
export const STATUS_BADGE: Record<Status, string> = { open: 'open', pending: 'waiting', closed: 'closed' };

export const PAGE_SIZE = 50;

export const listInbox = (f: Filters, offset: number) => rpc<InboxPage>('crm', 'inbox_list', {
  p_channel: f.channel || null, p_status: f.status || null, p_assigned: f.assigned,
  p_search: f.search.trim().slice(0, 100) || null, p_limit: PAGE_SIZE, p_offset: Math.max(0, offset)
});

export const findContact = (row: InboxRow) => rpc<ContactMatch>('crm', 'inbox_contact', {
  p_address: row.address || null, p_contact: isUuid(row.contact_id) ? row.contact_id : null
});

const chatId = (row: InboxRow) => {
  if (!isUuid(row.id)) throw new Error('Conversation not found');
  return row.id;
};

export async function loadThread(row: InboxRow): Promise<Thread> {
  if (row.channel === 'chat' || row.channel === 'whatsapp') {
    const id = chatId(row);
    const data = await api.get(`/api/chatbot/conversations/${id}`);
    api.post(`/api/chatbot/conversations/${id}/read`, {}).catch(() => null);
    return {
      messages: (data.messages || []).map((m: any) => ({
        key: String(m.id), from: m.sender === 'visitor' ? 'customer' : m.sender === 'system' ? 'system' : 'staff',
        name: m.sender === 'bot' ? 'Bot' : null, body: m.body, at: m.created_at,
        note: m.send_error || (m.wa_status ? `WhatsApp: ${m.wa_status}` : null)
      })),
      canReply: true, statuses: ['open', 'closed'],
      replyHint: row.channel === 'whatsapp' ? 'Sent on WhatsApp. Free replies only work within 24 hours of their last message.' : 'Sent in the website chat.'
    };
  }
  if (row.channel === 'email') {
    const data = await rpc<any>('chat', 'email_thread', { p_thread: chatId(row) });
    return {
      messages: (data.messages || []).map((m: any) => ({
        key: m.id, from: m.kind === 'inbound' ? 'customer' : m.kind === 'note' ? 'note' : 'staff',
        name: m.kind === 'inbound' ? (m.from_name || m.from_address) : m.author_name, body: m.body, at: m.created_at,
        note: m.status === 'failed' ? `Not sent: ${m.error || 'unknown error'}` : m.status === 'queued' || m.status === 'sending' ? 'Waiting to send' : null
      })),
      canReply: true, statuses: ['open', 'pending', 'closed'], replyHint: 'Sent by email from your shared inbox address.'
    };
  }
  const data = await rpc<any>('crm', 'inbox_thread', { p_channel: row.channel, p_key: row.id });
  const messages: Message[] = (data.messages || []).map((m: any, i: number) => ({
    key: `${i}`, from: m.from === 'customer' ? 'customer' : 'staff', name: m.name, body: m.body || '', at: m.at,
    note: m.error ? `Not sent: ${m.error}` : m.status ? `Status: ${m.status}` : null
  }));
  if (row.channel === 'social') {
    return {
      messages, canReply: true, statuses: ['open', 'closed'], link: data.link_url,
      replyHint: data.can_reply ? 'Posted on the network straight away.' : 'This account isn’t connected, so your reply is saved and copied for you to paste on the network.'
    };
  }
  return { messages, canReply: false, statuses: [], replyHint: 'Campaign messages are sent one way, so there is nothing to answer here.' };
}

export async function sendReply(row: InboxRow, body: string): Promise<string> {
  const text = body.trim();
  if (!text) throw new Error('Type a reply');
  if (text.length > 2000) throw new Error('Replies can be up to 2000 characters');
  if (row.channel === 'chat' || row.channel === 'whatsapp') {
    const sent = await api.post(`/api/chatbot/conversations/${chatId(row)}/reply`, { body: text });
    if (sent?.whatsapp_error) throw new Error(`Saved, but WhatsApp did not send it: ${sent.whatsapp_error}`);
    return 'Reply sent';
  }
  if (row.channel === 'email') {
    const sent = await rpc<any>('chat', 'email_reply', { p_thread: chatId(row), p_body: text });
    return sent?.connected === false ? 'Reply saved. It will send once email sending is set up.' : 'Reply queued to send';
  }
  if (row.channel === 'social') {
    const info = await rpc<any>('crm', 'inbox_thread', { p_channel: 'social', p_key: row.id });
    if (info.can_reply) {
      await socialApi('reply', { item: chatId(row), text });
      return 'Reply posted';
    }
    try { await navigator.clipboard.writeText(text); } catch { /* the reply is still saved */ }
    await rpc('social', 'inbox_update', { p_item: chatId(row), p_data: { reply_text: text } });
    return 'Reply saved and copied. Paste it on the network to post it.';
  }
  throw new Error('Campaign messages can’t be answered here');
}

export async function assignTo(row: InboxRow, userId: string | null) {
  if (userId !== null && !isUuid(userId)) throw new Error('Choose a team member');
  if (row.channel === 'chat' || row.channel === 'whatsapp') return api.post(`/api/chatbot/conversations/${chatId(row)}/assign`, { user_id: userId });
  if (row.channel === 'email') return rpc('chat', 'email_thread_update', { p_thread: chatId(row), p_assignee: userId, p_unassign: userId === null });
  if (row.channel === 'social') return rpc('social', 'inbox_update', { p_item: chatId(row), p_data: { assigned_to: userId || '' } });
  throw new Error('Campaign messages can’t be assigned');
}

export async function setStatus(row: InboxRow, status: Status) {
  if (row.channel === 'chat' || row.channel === 'whatsapp') {
    if (status === 'pending') throw new Error('Chats can be open or closed');
    return api.post(`/api/chatbot/conversations/${chatId(row)}/status`, { status });
  }
  if (row.channel === 'email') return rpc('chat', 'email_thread_update', { p_thread: chatId(row), p_status: status });
  if (row.channel === 'social') {
    if (status === 'pending') throw new Error('Social messages can be open or closed');
    return rpc('social', 'inbox_update', { p_item: chatId(row), p_data: { done: status === 'closed' } });
  }
  throw new Error('Campaign messages have no status');
}

// Website chat and WhatsApp: attach a contact to the conversation (chat.link_contact, the same call as Chat > Inbox).
// That also links the chat's website visitor, so their page views show on the contact (migration 8455).
export async function linkContact(row: InboxRow, contactId: string) {
  if (row.channel !== 'chat' && row.channel !== 'whatsapp') return false;
  await rpc('chat', 'link_contact', { p_conversation: chatId(row), p_contact: contactId });
  return true;
}
