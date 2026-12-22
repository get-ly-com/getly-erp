// Guests on a temporary access link (migration 8810). The sign-in service signs which areas they may use into their
// token (app_metadata.temp_access). The database refuses everything else on each call; this does the same for routes
// that work with a service's own key. Anything not listed here is refused.
const AREA_PATHS = {
  crm: ['crm'],
  projects: ['projects'],
  accounting: ['accounting'],
  inventory: ['inventory'],
  scheduler: ['scheduler'],
  hr: ['hr'],
  chat: ['chatbot']
};

const guestOf = (user) => (user && user.app_metadata && user.app_metadata.temp_access) || null;

// Why a guest can't make this request, or null when they can (and for everyone who isn't a guest)
const guestRefusal = (user, method, url) => {
  const guest = guestOf(user);
  if (!guest) return null;
  let path;
  try {
    path = decodeURIComponent(String(url).split('?')[0]).replace(/[\\/]+/g, '/').toLowerCase();
  } catch {
    return 'Not found';
  }
  const looking = method === 'GET' || method === 'HEAD';
  if (path === '/api/me' && looking) return null;
  const service = (/^\/api\/([a-z-]+)(\/|$)/.exec(path) || [])[1];
  const areas = Array.isArray(guest.areas) ? guest.areas : [];
  if (path.includes('..') || !areas.some((area) => Object.hasOwn(AREA_PATHS, area) && AREA_PATHS[area].includes(service))) {
    return 'Your temporary access doesn’t include this';
  }
  if (method === 'DELETE') return 'Temporary access can’t delete anything';
  if (!looking && guest.level !== 'edit') return 'Your temporary access is look only';
  return null;
};

module.exports = { guestOf, guestRefusal };
