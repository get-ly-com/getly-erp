// Where the offline worker (public/sw.js) is switched on: the live app's own pages. Not in development, where it would hide
// code changes, and not on public pages (shops, payment and signing links), whose visitors don't use the app.
const HOSTS = /^(app\.erpjoy\.com|[a-z0-9-]+\.vercel\.app)$/i;
const APP_PAGES = /^\/(dashboard|login)(\/|$)/;

export const wantsOfflineCache = (host: string, path: string) => HOSTS.test(host) && APP_PAGES.test(path);
