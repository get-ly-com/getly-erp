import { uploadFile } from '@/components/DocsUi';
import { rpc } from '@/lib/db';
import { readStored } from '@/lib/signFiles';
import { type Person, type Prep, type SignField, readPrep, toRequest } from '@/lib/signLayout';
import { type RecordSource, applyPrep } from '@/lib/signPdf';

// A signing request while it is being prepared, and how it is read from and written to the database.

export type Draft = {
  id: string | null; title: string; message: string; sequential: boolean; remindDays: number; expireDays: number;
  people: Person[]; fields: SignField[]; prep: Prep;
  record: Pick<RecordSource, 'type' | 'id' | 'print' | 'title'> | null;
  // The document before any text or pages were added. id is null until it is saved to Documents.
  base: { id: string | null; name: string; bytes: Uint8Array; made: boolean; uploaded: boolean };
  // The version people sign, when text or pages were added, and what was on it when it was made
  final: { id: string; key: string } | null;
};

export const prepKey = (prep: Prep) => (prep.blanks || prep.texts.some((t) => t.text.trim()) ? JSON.stringify(prep) : '');

const nameFor = (title: string) => `${(title.trim() || 'Document').replace(/[\\/:*?"<>|]/g, ' ').slice(0, 160)}`;
const asFile = (bytes: Uint8Array, name: string) => new File([bytes as BlobPart], name, { type: 'application/pdf' });

export async function openDraft(id: string): Promise<Draft> {
  const [request, more] = await Promise.all([rpc<any>('docs', 'sign_get', { p_request: id }), rpc<any>('docs', 'sign_more', { p_request: id })]);
  if (request.status !== 'draft') throw new Error('This request has been sent, so it can’t change. Cancel it and start a new one.');
  let baseId = request.document_id, path = request.source_path;
  if (more.base_document_id) {
    const doc = await rpc<any>('docs', 'sign_base_file', { p_request: id });
    if (!doc?.path) throw new Error('The original document is no longer in Documents. Start a new request.');
    baseId = more.base_document_id; path = doc.path;
  }
  const people: Person[] = request.signers.map((p: any) => ({ key: p.id, name: p.name, email: p.email || '', phone: p.phone || '', role: 'signer' as const, verify: more.verify.includes(p.position) }));
  const fields: SignField[] = request.fields.map((f: any, n: number) => ({
    id: `saved-${n}`, kind: f.kind, page: f.page, x: Number(f.x), y: Number(f.y), w: Number(f.w), h: Number(f.h), required: f.required, label: f.label || '',
    signer: request.signers.find((p: any) => p.position === f.signer)?.id || null
  }));
  const prep = readPrep(more.prep);
  return {
    id, title: request.title, message: request.message || '', sequential: request.sequential, remindDays: more.remind_days, expireDays: more.expire_days,
    people: [...people, ...more.copies.map((c: any, n: number) => ({ key: `copy-${n}`, name: c.name, email: c.email, phone: '', role: 'copy' as const, verify: false }))],
    fields, prep, record: null,
    base: { id: baseId, name: request.title, bytes: new Uint8Array(await readStored(path)), made: false, uploaded: false },
    final: more.base_document_id ? { id: request.document_id, key: prepKey(prep) } : null
  };
}

// Every file in Documents belongs to a workspace; signing files go in the general one
async function homeWorkspace(): Promise<string> {
  const list = await rpc<{ id: string; kind: string }[]>('docs', 'workspaces_list');
  const home = list.find((w) => w.kind === 'general') || list[0];
  if (!home) throw new Error('You need access to a workspace in Documents first.');
  return home.id;
}

// Saves files first, then the request. Returns the draft with its new ids, so saving again changes it instead of making another.
export async function saveDraft(draft: Draft): Promise<Draft> {
  let { base, final } = draft;
  const name = nameFor(draft.title);
  // Documents treats the same name as a new version of the same file, which would change a file already out for signing.
  // A short code keeps every signing file its own.
  const store = async (bytes: Uint8Array, label: string) =>
    (await uploadFile(asFile(bytes, `${name} (${label} ${crypto.randomUUID().slice(0, 8)}).pdf`), { workspace_id: await homeWorkspace() })).id as string;
  if (!base.id) base = { ...base, id: await store(base.bytes, 'original') };
  const key = prepKey(draft.prep);
  if (!key) final = null;
  else if (!final || final.key !== key) {
    const bytes = await applyPrep(base.bytes, draft.prep);
    final = { id: await store(bytes, 'to sign'), key };
  }
  const data = {
    title: draft.title.trim(), message: draft.message, sequential: draft.sequential, remind_days: draft.remindDays, expire_days: draft.expireDays,
    prep: key ? draft.prep : {}, document_id: final?.id || base.id, base_document_id: final ? base.id : null, ...toRequest(draft.people, draft.fields)
  };
  if (draft.id) {
    await rpc('docs', 'sign_save', { p_request: draft.id, p_data: data });
    return { ...draft, base, final };
  }
  const id = await rpc<string>('docs', 'sign_start', {
    p_data: { ...data, made: base.made, uploaded: base.uploaded, ...(draft.record ? { record_type: draft.record.type, record_id: draft.record.id, record_print: draft.record.print } : {}) }
  });
  return { ...draft, id, base, final };
}
