import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import ErrorNotice from '@/components/ErrorNotice';
import SignBuilder from '@/components/sign/SignBuilder';
import { newPerson } from '@/components/sign/SignPeople';
import SignSource, { type SignSettings } from '@/components/sign/SignSource';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { type Draft, openDraft, saveDraft } from '@/lib/signDraft';
import { readStored } from '@/lib/signFiles';
import { type SignField, newField } from '@/lib/signLayout';
import { type Letterhead, type RecordSource, filesToPdf, recordToPdf, tidyPdf } from '@/lib/signPdf';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';

// Prepare a document for signing.
//   /dashboard/docs/sign-builder                          choose what to sign
//   /dashboard/docs/sign-builder?type=quote&id=…          start from an invoice, quote or contract
//   /dashboard/docs/sign-builder?request=…                carry on with a draft

export default function SignBuilderPage() {
  return <AppShell><Builder /></AppShell>;
}

const one = (value: string | string[] | undefined) => (typeof value === 'string' ? value : '');
const RECORDS = ['invoice', 'quote', 'contract'];

function Builder() {
  const router = useRouter();
  const [settings, setSettings] = useState<SignSettings | null>(null);
  const [draft, setDraft] = useState<Draft | null>(null);
  const [record, setRecord] = useState<RecordSource | null>(null);
  const [dirty, setDirty] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const attempt = (task: () => Promise<void>) => run(async () => {
    setError('');
    try { await task(); } catch (err: any) { setError(err.message || 'That didn’t work. Please try again.'); }
  });

  const begin = (rules: SignSettings, bytes: Uint8Array, name: string, base: Partial<Draft['base']>, source: RecordSource | null, spot?: { page: number; y: number }) => {
    const signer = newPerson('signer', source ? { name: source.signer_name || '', email: source.signer_email || '' } : {});
    const fields: SignField[] = spot ? [
      newField('signature', spot.page, 0.25, spot.y + 0.03, signer.key, crypto.randomUUID()),
      newField('date', spot.page, 0.55, spot.y + 0.04, signer.key, crypto.randomUUID())] : [];
    setDraft({
      id: null, title: source?.title || name.replace(/\.[a-z0-9]{2,4}$/i, ''), message: '', sequential: true, remindDays: rules.remind_days, expireDays: rules.expire_days,
      people: [signer], fields, prep: { blanks: 0, texts: [] }, record: source,
      base: { id: null, name, bytes, made: false, uploaded: false, ...base }, final: null
    });
    setDirty(true);
  };

  const fromRecord = async (rules: SignSettings, type: string, id: string) => {
    const source = await rpc<RecordSource>('docs', 'sign_record_get', { p_type: type, p_id: id });
    if (source.open_request) {
      toast.info('This already has an open signing request', { detail: 'Finish or cancel that one first.' });
      await router.replace(`/dashboard/docs/sign?open=${source.open_request}`);
      return;
    }
    // A contract kept only as a file has no text here, so its file is picked next
    if (type === 'contract' && !source.body?.trim()) { setRecord(source); return; }
    const brand = await rpc<Letterhead>('accounting', 'document_branding', {}).catch(() => null);
    const made = await recordToPdf(source, brand);
    begin(rules, made.bytes, source.title, { made: true }, source, { page: made.signPage, y: made.signY });
  };

  useEffect(() => {
    if (!router.isReady) return;
    attempt(async () => {
      const rules = await rpc<SignSettings>('docs', 'sign_settings_get');
      setSettings(rules);
      const request = one(router.query.request), type = one(router.query.type), id = one(router.query.id);
      if (request) setDraft(await openDraft(request));
      else if (RECORDS.includes(type) && id) await fromRecord(rules, type, id);
    });
  }, [router.isReady]);

  useEffect(() => {
    if (!dirty) return;
    const warn = (event: BeforeUnloadEvent) => event.preventDefault();
    window.addEventListener('beforeunload', warn);
    return () => window.removeEventListener('beforeunload', warn);
  }, [dirty]);

  const save = async (current: Draft) => {
    const saved = await saveDraft(current);
    setDraft(saved);
    setDirty(false);
    return saved;
  };
  const send = () => attempt(async () => {
    const saved = await save(draft!);
    await rpc('docs', 'sign_send', { p_request: saved.id });
    if (settings?.email_ready) toast.success('Sent for signing', { detail: 'Each person gets their own link by email.' });
    else toast.info('Ready to sign, but not emailed', { detail: 'Email isn’t set up for this company. Copy each link and send it yourself.' });
    await router.push(`/dashboard/docs/sign?open=${saved.id}`);
  });

  return (
    <div className={`stack ${d.page}`}>
      <DocsNav />
      <div className="page-head">
        <div>
          <h1>{draft?.id ? 'Edit signing request' : 'New signing request'}</h1>
          <p className="muted">{record && !draft ? `${record.title}: choose the contract file people will sign.` : 'Choose the document, say who signs, and show them where.'}</p>
        </div>
        <Link className="button" href="/dashboard/docs/sign">Back to E-sign</Link>
      </div>
      {!draft && <ErrorNotice message={error} />}
      {draft ? (
        <SignBuilder draft={draft} busy={busy} error={error} onChange={(next) => { setDraft(next); setDirty(true); }}
          onSave={() => attempt(async () => { await save(draft); toast.success('Draft saved', { detail: 'You will find it in E-sign.' }); })} onSend={send} />
      ) : settings && !one(router.query.request) ? (
        <SignSource settings={settings} busy={busy} only={!!record}
          onFiles={(files) => attempt(async () => {
            if (files.reduce((sum, f) => sum + f.size, 0) > 20 * 1024 * 1024) throw new Error('Files can be up to 20 MB together.');
            begin(settings, await filesToPdf(files, settings.image_types), files[0].name, { uploaded: true }, record);
          })}
          onDocument={(doc) => attempt(async () => {
            const tidy = await tidyPdf(await readStored(doc.storage_path));
            begin(settings, tidy.bytes, doc.name, { id: tidy.changed ? null : doc.id }, record);
          })}
          onRecord={(type, id) => attempt(() => fromRecord(settings, type, id))} />
      ) : !error && <p className="muted" role="status">Opening…</p>}
    </div>
  );
}
