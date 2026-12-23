// Visitor blocking for proxy.ts (migration 8800): platform rules on every page, then the rules of the company whose
// public page is being opened. Returns the answer to send, or null to carry on.
import { NextResponse } from 'next/server';
import type { NextRequest } from 'next/server';
import { blockHtml, decide, pageText, sameplace } from '@/lib/shield';
import type { Compiled, Visit } from '@/lib/shield';
import { companyScope } from '@/lib/shieldScope';
import { recordBlock, rulesFor, shieldReady, visitOf } from '@/lib/shieldServer';

type Defer = (work: Promise<unknown>) => void;

// Where to send a blocked visitor, or null to show the block page. The platform closes this whole host, so sending
// someone elsewhere on it would only go round in circles.
function redirectFor(target: string | null, host: string, platform: boolean): string | null {
  if (!target) return null;
  try {
    const url = new URL(target);
    return platform && url.hostname === host.replace(/:\d+$/, '') ? null : url.toString();
  } catch { return null; }
}

function check(rules: Compiled | null, visit: Visit, req: NextRequest, isApi: boolean, defer: Defer): NextResponse | null {
  if (!rules) return null;
  const block = decide(rules, visit, isApi);
  if (!block) return null;
  const { pathname } = req.nextUrl;
  const host = (req.headers.get('x-forwarded-host') || req.headers.get('host') || '').split(',')[0].trim();
  const tenant = rules.config.tenant ?? null;
  const target = redirectFor(block.redirect, host, tenant === null);
  if (target && !isApi && sameplace(target, `https://${host}${pathname}`)) return null;
  recordBlock(tenant, visit, block, pathname, defer);
  const headers = { 'Cache-Control': 'private, no-store' };
  if (isApi) return NextResponse.json({ error: 'Access from your connection has been blocked' }, { status: 403, headers });
  if (target) return NextResponse.redirect(target, { status: 302, headers });
  return new NextResponse(blockHtml(pageText(rules.config, block.kind, visit.ip)), {
    status: 403, headers: { ...headers, 'Content-Type': 'text/html; charset=utf-8' }
  });
}

export async function shieldCheck(req: NextRequest, defer: Defer, shopSlug?: string | null): Promise<NextResponse | null> {
  if (!shieldReady()) return null;
  try {
    const { pathname } = req.nextUrl;
    const isApi = pathname.startsWith('/api/');
    const visit = visitOf((name) => req.headers.get(name) || '');
    const scope = shopSlug ? { kind: 'shop' as const, ref: shopSlug } : companyScope(pathname);
    // Both lists load at the same time, so a visitor never waits for one after the other
    const [platform, company] = await Promise.all([rulesFor('platform', null, defer), scope && rulesFor(scope.kind, scope.ref, defer)]);
    return check(platform, visit, req, isApi, defer) || check(company, visit, req, isApi, defer);
  } catch (err: any) {
    console.error('Visitor blocking check failed:', err?.message || err);
    return null;
  }
}
