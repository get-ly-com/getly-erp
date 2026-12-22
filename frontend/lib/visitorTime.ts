// Booking times in the visitor's own time zone, for the public booking pages. Pure, so it can be tested.
export const visitorZone = (): string => {
  try { return Intl.DateTimeFormat().resolvedOptions().timeZone || ''; } catch { return ''; }
};

const parts = (iso: string, zone: string) => {
  const found = Object.fromEntries(new Intl.DateTimeFormat('en-GB', {
    timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23'
  }).formatToParts(new Date(iso)).map((x) => [x.type, x.value]));
  return { date: `${found.year}-${found.month}-${found.day}`, time: `${found.hour}:${found.minute}` };
};

// The visitor's date and time for a moment, or null when their clock shows the same as the company's
export const localTime = (iso: string, companyZone: string, zone: string): { date: string; time: string } | null => {
  if (!iso || !zone || !companyZone) return null;
  try {
    const mine = parts(iso, zone);
    const theirs = parts(iso, companyZone);
    return mine.date === theirs.date && mine.time === theirs.time ? null : mine;
  } catch {
    return null;
  }
};

// Highest number of extra people someone may bring to this time
export const guestLimit = (maxGuests: number | undefined, seatsLeft: number | null | undefined): number => {
  const allowed = Math.max(0, Number(maxGuests) || 0);
  return typeof seatsLeft === 'number' ? Math.max(0, Math.min(allowed, seatsLeft - 1)) : allowed;
};

// The company logo's public address, without loading the signed-in client on a public page
export const publicLogo = (path: string): string =>
  `${process.env.NEXT_PUBLIC_SUPABASE_URL}/storage/v1/object/public/doc-logos/${path.split('/').map(encodeURIComponent).join('/')}`;
