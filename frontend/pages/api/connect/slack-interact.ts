import type { NextApiRequest, NextApiResponse } from 'next';
import { slackSignatureOk } from '@/lib/accountLinks';
import { userClient } from '@/lib/serverDb';
import { serverKey } from '@/lib/zatca/server';

// Slack's interactivity request URL (set it in the Slack app to https://<site>/api/connect/slack-interact).
// Slack signs the raw body; after the check, the one-time button token decides the Brain idea as
// the linked Get-ly person (planning.slack_act). The message is then updated with the outcome.
export const config = { api: { bodyParser: false } };

const readRaw = (req: NextApiRequest) => new Promise<string>((resolve, reject) => {
  let data = '';
  req.on('data', (chunk) => { data += chunk; if (data.length > 200000) reject(new Error('too large')); });
  req.on('end', () => resolve(data));
  req.on('error', reject);
});

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).end();
  let raw = '';
  try { raw = await readRaw(req); } catch { return res.status(413).end(); }
  if (!slackSignatureOk(raw, String(req.headers['x-slack-request-timestamp'] || ''), String(req.headers['x-slack-signature'] || ''))) {
    return res.status(401).json({ error: 'Bad signature' });
  }
  let payload: any = null;
  try { payload = JSON.parse(new URLSearchParams(raw).get('payload') || 'null'); } catch { payload = null; }
  const action = payload?.actions?.[0];
  if (!payload || payload.type !== 'block_actions' || !action || !['getly_approve', 'getly_reject'].includes(action.action_id)) return res.status(200).end();

  const decision = action.action_id === 'getly_approve' ? 'approve' : 'reject';
  let text: string;
  let ok = false;
  try {
    const { error } = await userClient('').schema('planning').rpc('slack_act', {
      p_key: serverKey(), p_token: String(action.value || ''), p_team: String(payload.team?.id || ''), p_slack_user: String(payload.user?.id || ''), p_decision: decision
    });
    if (error) throw new Error(error.message);
    ok = true;
    text = `${decision === 'approve' ? ':white_check_mark: Approved' : ':x: Rejected'} by <@${payload.user?.id}>`;
  } catch (err: any) {
    text = `:warning: ${String(err?.message || 'That did not work').slice(0, 300)}`;
  }
  if (payload.response_url) {
    const original = (payload.message?.blocks || []).filter((b: any) => !ok || b.type !== 'actions');
    await fetch(payload.response_url, {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(ok
        ? { replace_original: true, text, blocks: [...original, { type: 'context', elements: [{ type: 'mrkdwn', text }] }] }
        : { replace_original: false, response_type: 'ephemeral', text })
    }).catch(() => null);
  }
  res.status(200).end();
}
