// Content-Security-Policy. Scripts run only from this site and the outside hosts the app loads on
// purpose (Plaid and Lean bank linking, the barcode reader on jsDelivr, Stripe.js for showing an issued
// card's number in Stripe's own frames), and the analytics tags a shop owner can switch on for their web shop
// (Shop > Grow > Tracking: Google tag / Tag Manager, Meta pixel, TikTok pixel). jsDelivr serves any npm or GitHub file, so only the exact
// package and version the app loads (components/CountCamera.tsx) is allowed. Plugins, <base>
// changes and plain-http loads are blocked. Production only: development mode needs eval.
// 'unsafe-inline' stays because most pages are prerendered, so there is no per-request nonce.
const CSP = [
  "default-src 'self'",
  "script-src 'self' 'unsafe-inline' https://cdn.plaid.com https://cdn.leantech.me https://cdn.jsdelivr.net/npm/@zxing/library@0.21.3/ https://js.stripe.com https://challenges.cloudflare.com https://www.googletagmanager.com https://connect.facebook.net https://analytics.tiktok.com",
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
  // On-premises builds (GETLY_ONPREM=1): a self-contained server for scripts/onprem/release.mjs, in its own folder
  // Types are checked by the Vercel build of the same commit; a local dev server's stale .next/dev types would fail this one
  ...(process.env.GETLY_ONPREM ? { output: 'standalone', distDir: '.next-onprem', typescript: { ignoreBuildErrors: true } } : {}),
  // Marks ErpJoy's own wording in company screens, so a company can change it (scripts/words, Setup > Words and language)
  turbopack: { rules: { '*.tsx': { condition: { all: [{ not: 'foreign' }, { path: /(^|[\\/])(components|pages[\\/]dashboard)[\\/]/ }] }, loaders: [require.resolve('./scripts/words/loader.js')] } } },
  webpack: (config) => { config.module.rules.push({ test: /\.tsx$/, exclude: /node_modules/, enforce: 'pre', use: [require.resolve('./scripts/words/loader.js')] }); return config; },
  // proxy.ts handles trailing slashes, so erpjoy.com/store/... (which adds them) can pass shop pages on to this app
  skipTrailingSlashRedirect: true,
  env: {
    NEXT_PUBLIC_API_BASE_URL: process.env.NEXT_PUBLIC_API_BASE_URL || 'http://localhost:3000',
    NEXT_PUBLIC_SUPABASE_URL: process.env.NEXT_PUBLIC_SUPABASE_URL,
    NEXT_PUBLIC_SUPABASE_ANON_KEY: process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY,
    // Which release an error was seen in. Only the live app has one, so previews and local copies report nothing.
    NEXT_PUBLIC_RELEASE: process.env.ERROR_RELEASE || (process.env.VERCEL_ENV === 'production' ? process.env.VERCEL_GIT_COMMIT_SHA?.slice(0, 9) || process.env.VERCEL_DEPLOYMENT_ID || 'live' : ''),
  },
  // The browser calls /api/... on this same site and Vercel passes it on to the gateway.
  // One host for the browser means no cross-site requests, and people whose network can't
  // reach the gateway directly still get through.
  // A fallback rewrite runs only when no file or dynamic route here matches, so the app's own API
  // routes (including dynamic ones like /api/m/[token]) answer first and everything else still
  // goes to the gateway.
  async redirects() {
    // Engagement (migrations 420/421) stays switched off as a duplicate of Marketing: send its pages to Marketing.
    const eng = [['/dashboard/engagement/landing-pages/:p*', '/dashboard/marketing/pages'], ['/dashboard/engagement/contacts', '/dashboard/marketing/audience'],
      ['/dashboard/engagement/templates', '/dashboard/marketing/whatsapp/templates'], ['/dashboard/engagement/messages', '/dashboard/marketing/whatsapp'],
      ['/dashboard/engagement/settings', '/dashboard/marketing/settings'], ['/dashboard/engagement/:p*', '/dashboard/marketing'], ['/dashboard/engagement', '/dashboard/marketing']]
      .map(([source, destination]) => ({ source, destination, permanent: false }));
    // The app moved from /saas to /dashboard; old links, bookmarks and emailed links keep working.
    return [{ source: '/dashboard', destination: '/dashboard/today', permanent: false },
      { source: '/saas', destination: '/dashboard/today', permanent: false },
      { source: '/saas/:path*', destination: '/dashboard/:path*', permanent: false },
      // Approval chains moved from Integrations to Setup; alerts already sent, and the database functions that send them, use the old address.
      { source: '/dashboard/integrations/approval-chains', destination: '/dashboard/setup/approval-chains', permanent: false }, ...eng];
  },
  async rewrites() {
    const gateway = (process.env.NEXT_PUBLIC_API_BASE_URL || 'http://localhost:3000').replace(/\/+$/, '');
    // The public shop address: erpjoy.com/store/<name> passes on to /store/<name> here, which is the same page as /shop/<name>
    const store = [{ source: '/store/:slug', destination: '/shop/:slug' }, { source: '/store/:slug/:rest*', destination: '/shop/:slug/:rest*' }];
    // AI tools look here to learn how to sign in to /api/mcp (lib/mcp/site.ts). Some add the server's path at the end.
    const mcp = [['oauth-protected-resource', 'resource'], ['oauth-authorization-server', 'server']].flatMap(([file, about]) =>
      ['', '/api/mcp'].map((end) => ({ source: `/.well-known/${file}${end}`, destination: `/api/oauth/metadata?about=${about}` })));
    return { beforeFiles: [...store, ...mcp], afterFiles: [], fallback: [{ source: '/api/:path*', destination: `${gateway}/api/:path*` }] };
  },
  async headers() {
    return [
      {
        source: '/:path*',
        headers: [
          { key: 'X-Content-Type-Options', value: 'nosniff' },
          { key: 'Referrer-Policy', value: 'strict-origin-when-cross-origin' },
          { key: 'Permissions-Policy', value: 'camera=(self), microphone=(self), display-capture=(self), geolocation=(self)' },
          { key: 'Strict-Transport-Security', value: 'max-age=63072000; includeSubDomains' }
        ]
      },
      // SCORM course files bring their own scripts: /api/scorm/ answers with its own sandbox policy
      // (no allow-same-origin), so a course never runs as this site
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
        // The app can't be shown inside another site's frame. The public chat, booking, spreadsheet (/sheet/, embed codes only) and web
        // form pages are meant to be embedded on companies' own websites, so they stay framable. SCORM course
        // files (/api/scorm/) set their own headers allowing only this site to frame them.
        source: '/((?!chat/|book/|form/|sheet/|api/scorm/).*)',
        headers: [
          { key: 'X-Frame-Options', value: 'DENY' },
          { key: 'Content-Security-Policy', value: isProd ? `${CSP}; frame-ancestors 'none'` : "frame-ancestors 'none'" }
        ]
      }
    ];
  }
};

module.exports = nextConfig;
