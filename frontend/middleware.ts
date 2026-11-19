import { NextRequest, NextResponse } from 'next/server';

// api.get-ly.com shows the developer portal at its root. Every /api/... path on that host still
// reaches the gateway as before.
export function middleware(req: NextRequest) {
  const host = (req.headers.get('host') || '').toLowerCase();
  if (host.startsWith('api.') && req.nextUrl.pathname === '/') {
    const url = req.nextUrl.clone();
    url.pathname = '/developers';
    return NextResponse.rewrite(url);
  }
  return NextResponse.next();
}

export const config = { matcher: ['/'] };
