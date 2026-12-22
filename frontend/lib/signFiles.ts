import { BUCKET } from '@/components/DocsUi';
import { rpc } from '@/lib/db';
import { sha256Hex } from '@/lib/signPdf';
import { getSupabase } from '@/lib/supabase';

export async function readStored(path: string): Promise<ArrayBuffer> {
  const { data, error } = await getSupabase().storage.from(BUCKET).download(path);
  if (error || !data) throw new Error('That file could not be opened. Please try again.');
  return data.arrayBuffer();
}

export function saveAs(bytes: ArrayBuffer | Uint8Array, name: string) {
  const url = URL.createObjectURL(new Blob([bytes as BlobPart], { type: 'application/pdf' }));
  const a = document.createElement('a');
  a.href = url;
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 10000);
}

// Saves the signed copy only if it is still byte for byte the file that was signed. Either way it goes in the history.
export async function downloadSigned(requestId: string) {
  const file = await rpc<{ title: string; path: string; sha256: string | null } | null>('docs', 'sign_final_file', { p_request: requestId });
  if (!file?.path) throw new Error('The signed copy is not ready yet.');
  const bytes = await readStored(file.path);
  const same = !!file.sha256 && (await sha256Hex(bytes)) === file.sha256;
  await rpc('docs', 'sign_final_note', { p_request: requestId, p_ok: same });
  if (!same) throw new Error('This file no longer matches the copy that was signed, so it was not downloaded.');
  saveAs(bytes, `${file.title} (signed).pdf`);
}
