import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import type { SignSettings } from '@/components/sign/SignSource';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';

const KINDS = [['allow_quote', 'Quotes'], ['allow_invoice', 'Invoices'], ['allow_contract', 'Contracts'], ['allow_upload', 'Uploaded files']] as const;
const MAILS = [['invite', 'Asking someone to sign'], ['reminder', 'Reminder'], ['done', 'Signed copy']] as const;
const PICTURES = ['png', 'jpg', 'jpeg', 'webp', 'gif'];

export default function SignSettingsForm({ onClose }: { onClose: () => void }) {
  const [form, setForm] = useState<SignSettings | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const load = () => rpc<SignSettings>('docs', 'sign_settings_get').then((s) => { setForm(s); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('docs', 'sign_settings_save', { p_data: form });
        toast.success('Signing settings saved');
        onClose();
      } catch (err: any) { setError(err.message); }
    });
  };
  const words = (key: string) => form!.wording[key] ?? form!.default_wording[key];
  const setWords = (key: string, value: string) => setForm({ ...form!, wording: { ...form!.wording, [key]: value } });

  return (
    <Modal title="Signing settings" onClose={onClose} wide>
      {!form ? (error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonText lines={6} />) : (
        <form onSubmit={submit} className="stack">
          {!form.email_ready && <p className={d.notice}>Email isn’t set up for this company, so links have to be copied and sent by hand.</p>}
          <fieldset className={d.signerBox}>
            <legend>What can be sent for signing</legend>
            <div className={d.inlineActions}>
              {KINDS.map(([key, label]) => <label key={key} className={d.check}><input type="checkbox" checked={form[key]} onChange={(e) => setForm({ ...form, [key]: e.target.checked })} /> {label}</label>)}
            </div>
          </fieldset>
          <fieldset className={d.signerBox}>
            <legend>Pictures people can upload, besides PDF</legend>
            <div className={d.inlineActions}>
              {PICTURES.map((type) => (
                <label key={type} className={d.check}>
                  <input type="checkbox" checked={form.image_types.includes(type)} onChange={(e) => setForm({ ...form, image_types: e.target.checked ? [...form.image_types, type] : form.image_types.filter((t) => t !== type) })} /> {type.toUpperCase()}
                </label>
              ))}
            </div>
          </fieldset>
          <div className="form-grid">
            <label>Remind every (days, 0 for none)<input type="number" min={0} max={30} required value={form.remind_days} onChange={(e) => setForm({ ...form, remind_days: Number(e.target.value) })} /></label>
            <label>Link lasts (days, 0 for no end)<input type="number" min={0} max={365} required value={form.expire_days} onChange={(e) => setForm({ ...form, expire_days: Number(e.target.value) })} /></label>
          </div>
          <p className="muted small" style={{ margin: 0 }}>These are starting values. Each request can use its own. In the emails, {'{name}'}, {'{company}'}, {'{title}'}, {'{message}'} and {'{link}'} are filled in for you.</p>
          {MAILS.map(([key, label]) => (
            <details key={key}>
              <summary>Email: {label}</summary>
              <div className="stack" style={{ marginTop: 8 }}>
                <label>Subject<input maxLength={200} value={words(`${key}_subject`)} onChange={(e) => setWords(`${key}_subject`, e.target.value)} /></label>
                <label>Message<textarea rows={7} maxLength={4000} value={words(`${key}_body`)} onChange={(e) => setWords(`${key}_body`, e.target.value)} /></label>
              </div>
            </details>
          ))}
          <ErrorNotice message={error} />
          <div className="form-actions">
            <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save settings'}</button>
            <button type="button" onClick={onClose}>Cancel</button>
          </div>
        </form>
      )}
    </Modal>
  );
}
