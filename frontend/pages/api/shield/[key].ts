import type { NextApiRequest, NextApiResponse } from 'next';
import { decide, pageText } from '@/lib/shield';
import { recordBlock, rulesFor, visitOf } from '@/lib/shieldServer';
import { limitShared, shortHash } from '@/lib/serverDb';
import { hostAllowed, hostOf } from '@/lib/visitorTracking';

// GET /api/shield/<site key>?r=<referring page>&p=<path>   asked by frontend/public/embed/shield.js on a company's own website.
// -> { blocked: false } or { blocked: true, redirect, title, message }
// The visitor's address and country come from this server's own headers, never from the page. Only the company's listed
// domains get an answer. Any problem answers "not blocked".

const SITE_KEY = /^ejw_[0-9a-f]{24}$/;

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Cache-Control', 'private, no-store');
  if (req.method !== 'GET') { res.setHeader('Allow', 'GET'); return res.status(405).json({ error: 'Use GET' }); }
  const key = String(req.query.key || '');
  const site = hostOf(req.headers.origin) || hostOf(req.headers.referer);
  if (!SITE_KEY.test(key) || !site) return res.status(200).json({ blocked: false });

  const one = (value: string | string[] | undefined) => String(Array.isArray(value) ? value[0] : value || '');
  const visit = visitOf((name) => one(req.headers[name]), one(req.query.r).slice(0, 2000));
  try {
    await limitShared(`shield8800:${shortHash(visit.ip || 'unknown')}`, 120, 60);
    // Next API routes have no waitUntil; the count is written after a short pause while the server is still warm
    const background: Promise<unknown>[] = [];
    const rules = await rulesFor('site', key, (work) => { background.push(work); });
    const block = rules && hostAllowed(site, rules.config.domains || []) ? decide(rules, visit) : null;
    if (!rules || !block) { res.status(200).json({ blocked: false }); return void await Promise.allSettled(background); }
    recordBlock(rules.config.tenant ?? null, visit, block, `${site}${one(req.query.p)}`, (work) => { background.push(work); });
    res.status(200).json({ blocked: true, redirect: block.redirect, ...pageText(rules.config, block.kind, visit.ip) });
    await Promise.allSettled(background);
  } catch {
    if (!res.headersSent) res.status(200).json({ blocked: false });
  }
}
