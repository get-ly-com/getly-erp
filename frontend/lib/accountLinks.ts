// Server only. Connected accounts that use ErpJoy's own OAuth apps: Gmail and Outlook (each person
// sends email as themselves) and Slack (agent notifications and one-tap approvals for the company).
// Every connector is behind its env keys; without them it reports "needs keys" and does nothing.
//
// Env: GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET
//      MICROSOFT_CLIENT_ID, MICROSOFT_CLIENT_SECRET, MICROSOFT_TENANT (default "common")
//      SLACK_CLIENT_ID, SLACK_CLIENT_SECRET, SLACK_SIGNING_SECRET
import crypto from 'crypto';
import type { SupabaseClient } from '@supabase/supabase-js';
import { RouteError, call } from './serverDb';

export type LinkProvider = 'gmail' | 'outlook' | 'slack';
export const LINK_PROVIDERS: LinkProvider[] = ['gmail', 'outlook', 'slack'];

export const linkConfigured = (p: LinkProvider) => {
  if (p === 'gmail') return Boolean(process.env.GOOGLE_CLIENT_ID && process.env.GOOGLE_CLIENT_SECRET);
  if (p === 'outlook') return Boolean(process.env.MICROSOFT_CLIENT_ID && process.env.MICROSOFT_CLIENT_SECRET);
  return Boolean(process.env.SLACK_CLIENT_ID && process.env.SLACK_CLIENT_SECRET && process.env.SLACK_SIGNING_SECRET);
};
export const LINK_ENV: Record<LinkProvider, string[]> = {
  gmail: ['GOOGLE_CLIENT_ID', 'GOOGLE_CLIENT_SECRET'],
  outlook: ['MICROSOFT_CLIENT_ID', 'MICROSOFT_CLIENT_SECRET'],
  slack: ['SLACK_CLIENT_ID', 'SLACK_CLIENT_SECRET', 'SLACK_SIGNING_SECRET']
};

const GOOGLE_SCOPES = 'openid email profile https://www.googleapis.com/auth/gmail.send';
const MS_SCOPES = 'offline_access openid email profile User.Read Mail.Send';
// mode "read": also read mail, for email logging (crmEmailSync) and reply detection (crmReplies)
const GOOGLE_READ = ' https://www.googleapis.com/auth/gmail.readonly';
const MS_READ = ' Mail.Read';
const googleScopes = (mode?: string) => GOOGLE_SCOPES + (mode === 'read' ? GOOGLE_READ : '');
const msScopes = (mode?: string) => MS_SCOPES + (mode === 'read' ? MS_READ : '');
const SLACK_SCOPES = 'chat:write,channels:read,groups:read';
const msTenant = () => process.env.MICROSOFT_TENANT || 'common';

export const linkRedirect = (origin: string) => `${origin}/dashboard/integrations/link-callback`;

function requireKeys(p: LinkProvider) {
  if (!linkConfigured(p)) throw new RouteError(`${p === 'gmail' ? 'Gmail' : p === 'outlook' ? 'Outlook' : 'Slack'} needs keys on the server first: ${LINK_ENV[p].join(', ')}`, 503);
}

// mode "person" (Slack only): an owner or admin links their own Slack user for approvals
export function linkAuthorizeUrl(p: LinkProvider, state: string, origin: string, mode?: string) {
  requireKeys(p);
  const redirect = encodeURIComponent(linkRedirect(origin));
  const s = encodeURIComponent(`${p}${mode === 'person' || mode === 'read' ? `-${mode}` : ''}.${state}`);
  if (p === 'gmail') {
    return `https://accounts.google.com/o/oauth2/v2/auth?client_id=${encodeURIComponent(process.env.GOOGLE_CLIENT_ID!)}&redirect_uri=${redirect}`
      + `&response_type=code&scope=${encodeURIComponent(googleScopes(mode))}&access_type=offline&prompt=consent&include_granted_scopes=true&state=${s}`;
  }
  if (p === 'outlook') {
    return `https://login.microsoftonline.com/${msTenant()}/oauth2/v2.0/authorize?client_id=${encodeURIComponent(process.env.MICROSOFT_CLIENT_ID!)}`
      + `&redirect_uri=${redirect}&response_type=code&response_mode=query&scope=${encodeURIComponent(msScopes(mode))}&state=${s}`;
  }
  const scope = mode === 'person' ? `user_scope=${encodeURIComponent('identity.basic')}` : `scope=${encodeURIComponent(SLACK_SCOPES)}`;
  return `https://slack.com/oauth/v2/authorize?client_id=${encodeURIComponent(process.env.SLACK_CLIENT_ID!)}&${scope}&redirect_uri=${redirect}&state=${s}`;
}

async function json(response: Response, what: string) {
  const body: any = await response.json().catch(() => null);
  if (!response.ok || body?.ok === false) {
    throw new RouteError(`${what} said: ${body?.error_description || body?.error?.message || body?.error || response.statusText || 'no'}`, 502);
  }
  return body;
}

const form = (data: Record<string, string>) => new URLSearchParams(data).toString();
const formHeaders = { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' };
const expiry = (seconds: any) => new Date(Date.now() + Number(seconds || 3600) * 1000).toISOString();

// Swaps the code for tokens and finds out whose account it is
export async function linkExchange(p: LinkProvider, code: string, origin: string, mode?: string) {
  requireKeys(p);
  const redirect_uri = linkRedirect(origin);
  if (p === 'gmail') {
    const t = await json(await fetch('https://oauth2.googleapis.com/token', {
      method: 'POST', headers: formHeaders,
      body: form({ code, client_id: process.env.GOOGLE_CLIENT_ID!, client_secret: process.env.GOOGLE_CLIENT_SECRET!, redirect_uri, grant_type: 'authorization_code' })
    }), 'Google');
    const me = await json(await fetch('https://openidconnect.googleapis.com/v1/userinfo', { headers: { Authorization: `Bearer ${t.access_token}` } }), 'Google');
    return { tokens: t, link: { email: me.email, name: me.name || me.email, scopes: t.scope, expires_at: expiry(t.expires_in) } };
  }
  if (p === 'outlook') {
    const t = await json(await fetch(`https://login.microsoftonline.com/${msTenant()}/oauth2/v2.0/token`, {
      method: 'POST', headers: formHeaders,
      body: form({ code, client_id: process.env.MICROSOFT_CLIENT_ID!, client_secret: process.env.MICROSOFT_CLIENT_SECRET!, redirect_uri, grant_type: 'authorization_code', scope: msScopes(mode) })
    }), 'Microsoft');
    const me = await json(await fetch('https://graph.microsoft.com/v1.0/me', { headers: { Authorization: `Bearer ${t.access_token}` } }), 'Microsoft');
    return { tokens: t, link: { email: me.mail || me.userPrincipalName, name: me.displayName, scopes: t.scope, expires_at: expiry(t.expires_in) } };
  }
  const t = await json(await fetch('https://slack.com/api/oauth.v2.access', {
    method: 'POST', headers: formHeaders,
    body: form({ code, client_id: process.env.SLACK_CLIENT_ID!, client_secret: process.env.SLACK_CLIENT_SECRET!, redirect_uri })
  }), 'Slack');
  if (mode === 'person') return { tokens: null, link: { external_id: t.team?.id, slack_user: t.authed_user?.id } };
  return {
    tokens: { access_token: t.access_token, bot_user_id: t.bot_user_id },
    link: { name: t.team?.name, external_id: t.team?.id, slack_user: t.authed_user?.id, scopes: t.scope }
  };
}

async function refreshIfNeeded(db: SupabaseClient, tenant: string, p: LinkProvider, saved: any) {
  const tokens = saved.tokens || {};
  if (p === 'slack') return tokens.access_token as string;
  const fresh = saved.expires_at && new Date(saved.expires_at).getTime() > Date.now() + 60000;
  if (fresh || !tokens.refresh_token) return tokens.access_token as string;
  const url = p === 'gmail' ? 'https://oauth2.googleapis.com/token' : `https://login.microsoftonline.com/${msTenant()}/oauth2/v2.0/token`;
  const body = p === 'gmail'
    ? { client_id: process.env.GOOGLE_CLIENT_ID!, client_secret: process.env.GOOGLE_CLIENT_SECRET!, refresh_token: tokens.refresh_token, grant_type: 'refresh_token' }
    : { client_id: process.env.MICROSOFT_CLIENT_ID!, client_secret: process.env.MICROSOFT_CLIENT_SECRET!, refresh_token: tokens.refresh_token, grant_type: 'refresh_token', scope: MS_SCOPES };
  const t = await json(await fetch(url, { method: 'POST', headers: formHeaders, body: form(body) }), p === 'gmail' ? 'Google' : 'Microsoft');
  const merged = { ...tokens, ...t, refresh_token: t.refresh_token || tokens.refresh_token };
  await call(db, 'link_save_tokens', { p_tenant: tenant, p_provider: p, p_tokens: merged, p_expires_at: expiry(t.expires_in) });
  return merged.access_token as string;
}

export async function linkToken(db: SupabaseClient, tenant: string, p: LinkProvider) {
  requireKeys(p);
  const saved = await call<any>(db, 'link_tokens', { p_tenant: tenant, p_provider: p });
  return { token: await refreshIfNeeded(db, tenant, p, saved), saved };
}

// ---------------------------------------------------------------- email as the person

export type Mail = { to: string[]; subject: string; text: string; html?: string; cc?: string[] };
const EMAIL = /^[^\s@<>]+@[^\s@<>]+\.[^\s@<>]+$/;
const headerSafe = (v: string) => v.replace(/[\r\n]+/g, ' ').slice(0, 300);

export function checkMail(mail: Mail) {
  const to = (mail.to || []).map((t) => String(t).trim()).filter(Boolean);
  if (!to.length || to.length > 50 || !to.every((t) => EMAIL.test(t))) throw new RouteError('Give one to fifty valid email addresses');
  if (!String(mail.subject || '').trim()) throw new RouteError('Add a subject');
  if (String(mail.text || '').length > 100000) throw new RouteError('Keep the message under 100,000 characters');
  return { ...mail, to, cc: (mail.cc || []).filter((c) => EMAIL.test(c)) };
}

export function mimeMessage(from: string, mail: Mail) {
  const boundary = `getly-${crypto.randomBytes(8).toString('hex')}`;
  const b64 = (s: string) => Buffer.from(s, 'utf8').toString('base64');
  const lines = [
    `From: ${headerSafe(from)}`, `To: ${mail.to.map(headerSafe).join(', ')}`,
    ...(mail.cc?.length ? [`Cc: ${mail.cc.map(headerSafe).join(', ')}`] : []),
    `Subject: =?UTF-8?B?${b64(headerSafe(mail.subject))}?=`, 'MIME-Version: 1.0',
    `Content-Type: multipart/alternative; boundary="${boundary}"`, '',
    `--${boundary}`, 'Content-Type: text/plain; charset="UTF-8"', 'Content-Transfer-Encoding: base64', '', b64(mail.text || ''),
    ...(mail.html ? [`--${boundary}`, 'Content-Type: text/html; charset="UTF-8"', 'Content-Transfer-Encoding: base64', '', b64(mail.html)] : []),
    `--${boundary}--`
  ];
  return lines.join('\r\n');
}

// Sends from whichever of Gmail or Outlook this person connected (Gmail first if both)
export async function sendAsPerson(db: SupabaseClient, tenant: string, raw: Mail, prefer?: 'gmail' | 'outlook') {
  const mail = checkMail(raw);
  const overview = await call<any>(db, 'links_overview', { p_tenant: tenant });
  const mine = (overview.links as any[]).filter((l) => l.provider === 'gmail' || l.provider === 'outlook').map((l) => l.provider as 'gmail' | 'outlook');
  const p = prefer && mine.includes(prefer) ? prefer : mine.includes('gmail') ? 'gmail' : mine.includes('outlook') ? 'outlook' : null;
  if (!p) throw new RouteError('Connect Gmail or Outlook first (Integrations, Connectors)');
  try {
    const { token, saved } = await linkToken(db, tenant, p);
    if (p === 'gmail') {
      const raw64 = Buffer.from(mimeMessage(saved.email, mail)).toString('base64url');
      await json(await fetch('https://gmail.googleapis.com/gmail/v1/users/me/messages/send', {
        method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' }, body: JSON.stringify({ raw: raw64 })
      }), 'Gmail');
    } else {
      const response = await fetch('https://graph.microsoft.com/v1.0/me/sendMail', {
        method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({
          message: {
            subject: mail.subject,
            body: { contentType: mail.html ? 'HTML' : 'Text', content: mail.html || mail.text },
            toRecipients: mail.to.map((address) => ({ emailAddress: { address } })),
            ccRecipients: (mail.cc || []).map((address) => ({ emailAddress: { address } }))
          },
          saveToSentItems: true
        })
      });
      if (!response.ok) await json(response, 'Outlook');
    }
    await call(db, 'link_result', { p_tenant: tenant, p_provider: p, p_ok: true, p_error: null, p_result: { sent_to: mail.to.length, at: new Date().toISOString() } });
    return { provider: p, from: saved.email as string };
  } catch (err: any) {
    if (err?.status === 502) await call(db, 'link_result', { p_tenant: tenant, p_provider: p, p_ok: false, p_error: err.message, p_result: null }).catch(() => null);
    throw err;
  }
}

// ---------------------------------------------------------------- Slack

export async function slackApi(token: string, method: string, body: Record<string, unknown>) {
  return json(await fetch(`https://slack.com/api/${method}`, {
    method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json; charset=utf-8' }, body: JSON.stringify(body)
  }), 'Slack');
}

export async function slackChannels(db: SupabaseClient, tenant: string) {
  const { token } = await linkToken(db, tenant, 'slack');
  const r = await json(await fetch('https://slack.com/api/conversations.list?types=public_channel,private_channel&exclude_archived=true&limit=200', {
    headers: { Authorization: `Bearer ${token}` }
  }), 'Slack');
  return (r.channels || []).map((c: any) => ({ id: c.id, name: c.name, member: Boolean(c.is_member) }));
}

async function slackTarget(db: SupabaseClient, tenant: string) {
  const { token, saved } = await linkToken(db, tenant, 'slack');
  const channel = saved.settings?.channel_id;
  if (!channel) throw new RouteError('Choose a Slack channel for ErpJoy first');
  return { token, channel };
}

// A plain notification from an agent (or anything else in ErpJoy) to the company's channel
export async function slackNotify(db: SupabaseClient, tenant: string, text: string, link?: string) {
  const { token, channel } = await slackTarget(db, tenant);
  const blocks: any[] = [{ type: 'section', text: { type: 'mrkdwn', text: text.slice(0, 2900) } }];
  if (link) blocks.push({ type: 'actions', elements: [{ type: 'button', text: { type: 'plain_text', text: 'Open in ErpJoy' }, url: link }] });
  try {
    await slackApi(token, 'chat.postMessage', { channel, text: text.slice(0, 2900), blocks });
    await call(db, 'link_result', { p_tenant: tenant, p_provider: 'slack', p_ok: true, p_error: null, p_result: { posted: 1, at: new Date().toISOString() } });
  } catch (err: any) {
    await call(db, 'link_result', { p_tenant: tenant, p_provider: 'slack', p_ok: false, p_error: err.message, p_result: null }).catch(() => null);
    throw err;
  }
}

// Each idea waiting for a decision goes to the channel with Approve / Reject buttons
export async function slackSendApprovals(db: SupabaseClient, tenant: string, origin: string) {
  const { token, channel } = await slackTarget(db, tenant);
  const items = await call<any[]>(db, 'slack_pending', { p_tenant: tenant, p_limit: 10 });
  for (const item of items) {
    await slackApi(token, 'chat.postMessage', {
      channel, text: `Needs your decision: ${item.title}`,
      blocks: [
        { type: 'section', text: { type: 'mrkdwn', text: `*Needs your decision*\n*${String(item.title).slice(0, 200)}*\n${String(item.summary || '').slice(0, 1500)}` } },
        { type: 'actions', elements: [
          { type: 'button', style: 'primary', text: { type: 'plain_text', text: 'Approve' }, action_id: 'getly_approve', value: item.token },
          { type: 'button', style: 'danger', text: { type: 'plain_text', text: 'Reject' }, action_id: 'getly_reject', value: item.token },
          { type: 'button', text: { type: 'plain_text', text: 'Open in ErpJoy' }, url: `${origin}/dashboard/brain` }
        ] }
      ]
    });
  }
  await call(db, 'link_result', { p_tenant: tenant, p_provider: 'slack', p_ok: true, p_error: null, p_result: { approvals_sent: items.length, at: new Date().toISOString() } });
  return items.length;
}

// Slack signs every interactivity request: v0=HMAC_SHA256(secret, "v0:{ts}:{body}")
export function slackSignatureOk(rawBody: string, timestamp: string, signature: string) {
  const secret = process.env.SLACK_SIGNING_SECRET;
  if (!secret || !timestamp || !signature) return false;
  if (Math.abs(Date.now() / 1000 - Number(timestamp)) > 300) return false;
  const expected = `v0=${crypto.createHmac('sha256', secret).update(`v0:${timestamp}:${rawBody}`).digest('hex')}`;
  const a = Buffer.from(expected); const b = Buffer.from(signature);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

// Best effort: tell the provider to forget the tokens when someone disconnects
export async function linkRevoke(p: LinkProvider, tokens: any) {
  if (!tokens?.access_token) return;
  try {
    if (p === 'gmail') await fetch(`https://oauth2.googleapis.com/revoke?token=${encodeURIComponent(tokens.refresh_token || tokens.access_token)}`, { method: 'POST' });
    if (p === 'slack') await fetch('https://slack.com/api/auth.revoke', { method: 'POST', headers: { Authorization: `Bearer ${tokens.access_token}` } });
    // Microsoft has no token revoke endpoint for delegated tokens; deleting ours is the disconnect
  } catch { /* the tokens are deleted on our side either way */ }
}
