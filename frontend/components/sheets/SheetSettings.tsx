// Company settings for spreadsheets: share alerts, the email wording, and whether embed codes are allowed
import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

type Settings = { alert_app: boolean; alert_email: boolean; embeds_allowed: boolean; email_subject: string; email_body: string };

export default function SheetSettings({ onClose }: { onClose: () => void }) {
  const [form, setForm] = useState<Settings | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => { rpc<Settings>('docs', 'sheet_settings_read').then(setForm, (err) => setError(err.message)); }, []);
  const set = (part: Partial<Settings>) => setForm((f) => (f ? { ...f, ...part } : f));
  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try { await rpc('docs', 'sheet_settings_save', { p_data: form }); toast.success('Settings saved'); onClose(); } catch (err: any) { setError(err.message); }
    });
  };
  const tick = (key: 'alert_app' | 'alert_email' | 'embeds_allowed', label: string) => (
    <label className="check" style={{ display: 'flex', gap: 8, alignItems: 'center' }}><input type="checkbox" checked={Boolean(form?.[key])} onChange={(e) => set({ [key]: e.target.checked })} style={{ width: 'auto' }} /> {label}</label>
  );
  return (
    <Modal title="Spreadsheet settings" onClose={onClose} wide>
      <form onSubmit={save} className="stack">
        {!form ? !error && <SkeletonText lines={5} /> : (
          <>
            {tick('alert_app', 'Tell people in the app when a spreadsheet is shared with them')}
            {tick('alert_email', 'Email them too')}
            {form.alert_email && (
              <>
                <label>Email subject<input value={form.email_subject} maxLength={200} required onChange={(e) => set({ email_subject: e.target.value })} /></label>
                <label>Email<textarea value={form.email_body} rows={8} maxLength={4000} required onChange={(e) => set({ email_body: e.target.value })} /></label>
                <p className="muted small" style={{ margin: 0 }}>These are filled in for you: {'{person}'}, {'{sender}'}, {'{sheet}'}, {'{company}'} and {'{link}'}.</p>
              </>
            )}
            {tick('embeds_allowed', 'Allow spreadsheets to be shown on web pages. Switching this off stops every embed code at once')}
          </>
        )}
        {error && <p className="error" role="alert">{error}</p>}
        <div className="row-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={!form || busy}>{busy ? 'Saving…' : 'Save settings'}</button></div>
      </form>
    </Modal>
  );
}
