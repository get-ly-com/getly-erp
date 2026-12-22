// The two ends of the "Allow" page. Browser safe.

// Where the answer goes, in words. The tool chose its own name, so this is the part that can be trusted.
export const returnsTo = (redirect: string) => {
  try {
    const url = new URL(redirect);
    if (['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)) return 'an app on this computer';
    if (url.protocol !== 'https:') return `the app on this device that opens ${url.protocol}// links`;
    return url.host;
  } catch { return ''; }
};

export const answerUrl = (redirect: string, values: Record<string, string>) => {
  const url = new URL(redirect);
  Object.entries(values).forEach(([key, value]) => { if (value) url.searchParams.set(key, value); });
  return url.toString();
};
