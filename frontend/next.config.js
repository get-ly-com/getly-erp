// Content-Security-Policy. Scripts run only from this site and the outside hosts the app loads on
// purpose (Plaid and Lean bank linking, the barcode reader on jsDelivr, Stripe.js for showing an issued
// card's number in Stripe's own frames). Plugins, <base>
// changes and plain-http loads are blocked. Production only: development mode needs eval.
// 'unsafe-inline' stays because most pages are prerendered, so there is no per-request nonce.
const CSP = [
  "default-src 'self'",
  "script-src 'self' 'unsafe-inline' https://cdn.plaid.com https://cdn.leantech.me https://cdn.jsdelivr.net https://js.stripe.com",
  "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com",
  "font-src 'self' data: https://fonts.gstatic.com",
  "img-src 'self' data: blob: https:",
  "media-src 'self' data: blob: https:",
  "connect-src 'self' https: wss:",
  "frame-src 'self' https:",
  "worker-src 'self' blob:",
  "manifest-src 'self'",
  "object-src 'none'",
  "base-uri 'self'",
  "form-action 'self' https:",
  'upgrade-insecure-requests',
].join('; ');
const isProd = process.env.NODE_ENV === 'production';

/** @type {import('next').NextConfig} */
const nextConfig = {
  reactStrictMode: true,
  env: {
    NEXT_PUBLIC_API_BASE_URL: process.env.NEXT_PUBLIC_API_BASE_URL || 'http://localhost:3000',
    NEXT_PUBLIC_SUPABASE_URL: process.env.NEXT_PUBLIC_SUPABASE_URL,
    NEXT_PUBLIC_SUPABASE_ANON_KEY: process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY,
  },
  // The browser calls /api/... on this same site and Vercel passes it on to the gateway.
  // One host for the browser means no cross-site requests, and people whose network can't
  // reach the gateway directly still get through.
  // A fallback rewrite runs only when no file or dynamic route here matches, so the app's own API
  // routes (including dynamic ones like /api/m/[token]) answer first and everything else still
  // goes to the gateway.
  async redirects() {
    // Engagement (migrations 420/421) stays switched off as a duplicate of Marketing: send its pages to Marketing.
    const eng = [['/saas/engagement/landing-pages/:p*', '/saas/marketing/pages'], ['/saas/engagement/contacts', '/saas/marketing/audience'],
      ['/saas/engagement/templates', '/saas/marketing/whatsapp/templates'], ['/saas/engagement/messages', '/saas/marketing/whatsapp'],
      ['/saas/engagement/settings', '/saas/marketing/settings'], ['/saas/engagement/:p*', '/saas/marketing'], ['/saas/engagement', '/saas/marketing']]
      .map(([source, destination]) => ({ source, destination, permanent: false }));
    return [{ source: '/saas', destination: '/saas/today', permanent: false },
      { source: '/dashboard', destination: '/dashboard/today', permanent: false }, ...eng];
  },
  async rewrites() {
    const gateway = (process.env.NEXT_PUBLIC_API_BASE_URL || 'http://localhost:3000').replace(/\/+$/, '');
    // /dashboard is the public name for the app; the pages still live under pages/saas.
    return { beforeFiles: [{ source: '/dashboard/:path*', destination: '/saas/:path*' }], afterFiles: [], fallback: [{ source: '/api/:path*', destination: `${gateway}/api/:path*` }] };
  },
  async headers() {
    return [
      {
        source: '/:path*',
        headers: [
          { key: 'X-Content-Type-Options', value: 'nosniff' },
          { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
          { key: 'Permissions-Policy', value: 'camera=(self), microphone=(self), display-capture=(self), geolocation=()' },
          { key: 'Strict-Transport-Security', value: 'max-age=63072000; includeSubDomains' }
        ]
      },
      // SCORM course files bring their own scripts, so they keep their own headers
      ...(isProd ? [{ source: '/((?!api/scorm/).*)', headers: [{ key: 'Content-Security-Policy', value: CSP }] }] : []),
      {
        // The service worker must always be fresh so a new release reaches installed apps
        source: '/sw.js',
        headers: [
          { key: 'Cache-Control', value: 'no-cache' },
          { key: 'Service-Worker-Allowed', value: '/' }
        ]
      },
      {
        // The app can't be shown inside another site's frame. The public chat, booking and web
        // form pages are meant to be embedded on companies' own websites, so they stay framable. SCORM course
        // files (/api/scorm/) set their own headers allowing only this site to frame them.
        source: '/((?!chat/|book/|form/|api/scorm/).*)',
        headers: [
          { key: 'X-Frame-Options', value: 'DENY' },
          { key: 'Content-Security-Policy', value: isProd ? `${CSP}; frame-ancestors 'none'` : "frame-ancestors 'none'" }
        ]
      }
    ];
  }
};

module.exports = nextConfig;
