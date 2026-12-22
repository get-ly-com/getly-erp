import type { SupabaseClient } from '@supabase/supabase-js';

// A signed file address keeps working until it runs out, even after a temporary access link has ended, so the
// database doesn't let guests make one (migration 8810). For guests the same calls fetch the file as themselves
// and answer with an address that only works in this tab.
const SHOWN = /^(image\/(png|jpeg|gif|webp|avif|heic)|application\/pdf|audio\/[\w.+-]+|video\/[\w.+-]+|text\/plain|text\/csv)$/;

// Anything a browser could run as a page (HTML, SVG) becomes a plain download, because this address is on our own site
export const safeType = (type: string) => { const t = type.split(';')[0].trim().toLowerCase(); return SHOWN.test(t) ? t : 'application/octet-stream'; };

export const guardGuestFiles = (client: SupabaseClient) => {
  const storage = client.storage as any;
  const from = storage.from.bind(storage);
  const isGuest = async () => Boolean(((await client.auth.getSession()).data.session?.user?.app_metadata as any)?.temp_access);
  storage.from = (bucket: string) => {
    const files = from(bucket);
    const [one, many] = [files.createSignedUrl.bind(files), files.createSignedUrls.bind(files)];
    const fetched = async (path: string) => {
      const { data, error } = await files.download(path);
      return error || !data ? { data: null, error } : { data: { signedUrl: URL.createObjectURL(new Blob([data], { type: safeType(data.type) })) }, error: null };
    };
    files.createSignedUrl = async (path: string, ...rest: unknown[]) => ((await isGuest()) ? fetched(path) : one(path, ...rest));
    files.createSignedUrls = async (paths: string[], ...rest: unknown[]) => {
      if (!(await isGuest())) return many(paths, ...rest);
      const data = await Promise.all(paths.map(async (path) => { const r = await fetched(path); return { path, signedUrl: r.data?.signedUrl || '', error: r.error ? 'Not found' : null }; }));
      return { data, error: null };
    };
    return files;
  };
  return client;
};
