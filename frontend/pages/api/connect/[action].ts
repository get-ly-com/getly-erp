import type { NextApiRequest, NextApiResponse } from 'next';
import {
  LINK_ENV, LINK_PROVIDERS, LinkProvider, linkAuthorizeUrl, linkConfigured, linkExchange, linkRevoke,
  sendAsPerson, slackChannels, slackNotify, slackSendApprovals
} from '@/lib/accountLinks';
import { gcConfigured } from '@/lib/gocardlessBank';
import { RouteError, appOrigin, call, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/connect/<action> { tenant, ... } — Gmail, Outlook and Slack connected accounts.
//   status                      -> what is connected and which connectors still need keys
//   start      {provider, mode} -> {url} to the provider's sign-in
//   finish     {provider, mode, state, code}
//   disconnect {provider}
//   send-test  {}               -> emails the person themself from their connected mailbox
//   send       {to, subject, text, html?, prefer?}
//   slack-channels | slack-channel {id, name} | slack-test | slack-approvals | slack-notify {text, link?}
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { tenant, db, token } = signedIn(req);
    const action = String(req.query.action || '');
    const b = req.body || {};
    const provider = String(b.provider || '') as LinkProvider;
    const origin = appOrigin(req);
    const needProvider = () => { if (!LINK_PROVIDERS.includes(provider)) throw new RouteError('Choose Gmail, Outlook or Slack'); };

    switch (action) {
      case 'status': {
        const overview = await call<any>(db, 'links_overview', { p_tenant: tenant });
        const keys = Object.fromEntries(LINK_PROVIDERS.map((p) => [p, { configured: linkConfigured(p), env: LINK_ENV[p] }]));
        return res.json({ ...overview, keys: { ...keys, gocardless_bank_data: { configured: gcConfigured(), env: ['GOCARDLESS_SECRET_ID', 'GOCARDLESS_SECRET_KEY'] } } });
      }
      case 'start': {
        needProvider();
        const mode = b.mode === 'person' ? 'person' : b.mode === 'read' && (provider === 'gmail' || provider === 'outlook') ? 'read' : undefined;
        if (!linkConfigured(provider)) linkAuthorizeUrl(provider, '', origin); // throws the "needs keys" message
        const begun = await call<any>(db, 'link_begin', { p_tenant: tenant, p_provider: provider });
        return res.json({ url: linkAuthorizeUrl(provider, begun.state, origin, mode) });
      }
      case 'finish': {
        needProvider();
        limit(`link:${subOf(token)}`, 10);
        const code = String(b.code || '');
        if (!code) throw new RouteError('The sign-in didn’t finish');
        const mode = b.mode === 'person' ? 'person' : b.mode === 'read' && (provider === 'gmail' || provider === 'outlook') ? 'read' : undefined;
        const got = await linkExchange(provider, code, origin, mode);
        if (mode === 'person') {
          await call(db, 'slack_link_person', { p_tenant: tenant, p_state: String(b.state || ''), p_team: got.link.external_id, p_slack_user: got.link.slack_user });
          return res.json({ ok: true, name: 'your Slack user' });
        }
        await call(db, 'link_complete', { p_tenant: tenant, p_provider: provider, p_state: String(b.state || ''), p_tokens: got.tokens, p_link: got.link });
        return res.json({ ok: true, name: (got.link as any).email || (got.link as any).name || provider });
      }
      case 'disconnect': {
        needProvider();
        const out = await call<any>(db, 'link_disconnect', { p_tenant: tenant, p_provider: provider });
        await linkRevoke(provider, out?.tokens);
        return res.json({ ok: true });
      }
      case 'send-test': {
        limit(`mail:${subOf(token)}`, 5);
        const overview = await call<any>(db, 'links_overview', { p_tenant: tenant });
        const links = overview.links as any[];
        const mine = links.find((l) => l.provider === provider) || links.find((l) => l.provider === 'gmail' || l.provider === 'outlook');
        if (!mine?.email) throw new RouteError('Connect Gmail or Outlook first');
        const sent = await sendAsPerson(db, tenant, {
          to: [mine.email], subject: 'ErpJoy can send email as you',
          text: 'This test was sent by ErpJoy from your own mailbox. Invoices, reminders and replies you send from ErpJoy will now come from this address.'
        }, mine.provider);
        return res.json({ ok: true, ...sent });
      }
      case 'send': {
        limit(`mail:${subOf(token)}`, 20);
        const to = Array.isArray(b.to) ? b.to : String(b.to || '').split(',');
        const sent = await sendAsPerson(db, tenant, {
          to, cc: Array.isArray(b.cc) ? b.cc : [], subject: String(b.subject || ''), text: String(b.text || ''), html: b.html ? String(b.html) : undefined
        }, b.prefer);
        return res.json({ ok: true, ...sent });
      }
      case 'slack-channels':
        return res.json({ channels: await slackChannels(db, tenant) });
      case 'slack-channel':
        await call(db, 'slack_set_channel', { p_tenant: tenant, p_channel_id: String(b.id || ''), p_channel_name: String(b.name || '') });
        return res.json({ ok: true });
      case 'slack-test':
        limit(`slack:${subOf(token)}`, 5);
        await slackNotify(db, tenant, ':wave: ErpJoy is connected. Agent notifications and approvals will arrive in this channel.', `${origin}/dashboard/today`);
        return res.json({ ok: true });
      case 'slack-notify':
        limit(`slack:${subOf(token)}`, 30);
        if (!String(b.text || '').trim()) throw new RouteError('Say what to post');
        if (String(b.text).length > 1000) throw new RouteError('Keep the message under 1,000 characters');
        // Links in company posts must point back into this app (the channel is shared by the whole company)
        const link = b.link && String(b.link).startsWith(`${origin}/`) ? String(b.link) : undefined;
        await slackNotify(db, tenant, String(b.text), link);
        return res.json({ ok: true });
      case 'slack-approvals':
        limit(`slack:${subOf(token)}`, 5);
        return res.json({ sent: await slackSendApprovals(db, tenant, origin) });
      default:
        throw new RouteError('Unknown action', 404);
    }
  } catch (err) {
    sendError(res, err);
  }
}
