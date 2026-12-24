import type { SupabaseClient } from '@supabase/supabase-js';

type SignOptions = { download?: string | boolean } & Record<string, unknown>;

// The storage library encodes a download name twice, so "عقد (1).txt" was saved as "%D8%B9... %281%29.txt".
// Ask it for the address without the name and add the name here, encoded once.
const splitName = (options?: SignOptions) => {
  if (typeof options?.download !== 'string' || !options.download) return { name: '', rest: options };
  const { download, ...rest } = options;
  return { name: download, rest };
};

const withName = (url: string, name: string) =>
  name && url ? `${url}${url.includes('?') ? '&' : '?'}${new URLSearchParams({ download: name })}` : url;

export const keepDownloadNames = (client: SupabaseClient) => {
  const storage = client.storage as any;
  const from = storage.from.bind(storage);
  storage.from = (bucket: string) => {
    const files = from(bucket);
    const [one, many] = [files.createSignedUrl.bind(files), files.createSignedUrls.bind(files)];
    files.createSignedUrl = async (path: string, seconds: number, options?: SignOptions) => {
      const { name, rest } = splitName(options);
      const result = await one(path, seconds, rest);
      return result.data ? { ...result, data: { ...result.data, signedUrl: withName(result.data.signedUrl, name) } } : result;
    };
    files.createSignedUrls = async (paths: string[], seconds: number, options?: SignOptions) => {
      const { name, rest } = splitName(options);
      const result = await many(paths, seconds, rest);
      return result.data ? { ...result, data: result.data.map((f: any) => ({ ...f, signedUrl: withName(f.signedUrl, name) })) } : result;
    };
    return files;
  };
  return client;
};
