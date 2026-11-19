import type { NextApiRequest, NextApiResponse } from 'next';
import { aiConnected, claude, textOf } from '@/lib/claude';
import { limit, RouteError, sendError, signedIn, subOf } from '@/lib/serverDb';

// Claude suggests other wordings for one part of a landing page (heading, text or button).
// The person picks one in the editor; nothing is saved here. Needs ANTHROPIC_API_KEY.

const KINDS: Record<string, string> = {
  heading: 'a landing page heading (short, under 12 words)',
  text: 'the body text under a landing page heading (1 to 3 sentences)',
  button: 'a button label (2 to 5 words)'
};
const TONES = ['friendly', 'professional', 'bold', 'simple'];
const cap = (value: unknown, n: number) => String(value ?? '').slice(0, n);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    if (!aiConnected()) throw new RouteError('Claude isn’t connected on this server yet, so suggestions are off.', 501);
    limit(`mkt-copy:${subOf(token)}`, 20);

    const kind = cap(req.body?.kind, 20);
    if (!KINDS[kind]) throw new RouteError('Pick a heading, text or button');
    const tone = TONES.includes(req.body?.tone) ? req.body.tone : 'friendly';
    const pageId = cap(req.body?.page, 40);
    // Only someone who can open this page (same company, row-level security) gets suggestions for it
    const { data: detail, error } = await db.schema('marketing').rpc('page_detail', { p_tenant: tenant, p_id: pageId });
    if (error || !detail?.page) throw new RouteError('Page not found', 404);

    const current = cap(req.body?.current, 2000).trim();
    const page = detail.page;
    const others = (Array.isArray(page.blocks) ? page.blocks : [])
      .map((b: any) => [b.heading, b.text].filter(Boolean).join(' - '))
      .filter(Boolean).slice(0, 6).map((t: string) => cap(t, 300));

    const prompt = [
      `Write 3 different versions of ${KINDS[kind]} for ${cap(detail.company, 120) || 'a small business'}.`,
      `Page title: ${cap(page.title, 150)}`,
      page.description ? `About the page: ${cap(page.description, 300)}` : '',
      others.length ? `Other text on the page:\n${others.join('\n')}` : '',
      current ? `Current wording: "${current}"` : 'There is no wording yet.',
      `Tone: ${tone}. Plain words, no hype, no exclamation marks, no emoji, no made-up numbers or claims. Each version takes a different angle.`,
      'Reply with JSON only: {"options":["...","...","..."]}'
    ].filter(Boolean).join('\n');

    const reply = await claude({ max_tokens: 800, messages: [{ role: 'user', content: prompt }] });
    const json = JSON.parse((/\{[\s\S]*\}/.exec(textOf(reply.content)) || ['{}'])[0]);
    const max = kind === 'button' ? 60 : kind === 'heading' ? 200 : 5000;
    const options = (Array.isArray(json?.options) ? json.options : [])
      .map((o: unknown) => cap(o, max).trim().replace(/^["']|["']$/g, ''))
      .filter((o: string) => o && o !== current).slice(0, 3);
    if (!options.length) throw new RouteError('No suggestions came back. Try again.', 502);
    return res.status(200).json({ options });
  } catch (err) {
    return sendError(res, err);
  }
}
