import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/customer-onboarding.module.css';

// Public request form. The link is the only key; a wrong, switched-off or deleted link shows the same message.
export default function TaskRequest() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [form, setForm] = useState<any>(null);
  const [state, setState] = useState<'loading' | 'ok' | 'missing' | 'sent'>('loading');
  const [values, setValues] = useState<Record<string, string>>({});
  const [name, setName] = useState('');
  const [website, setWebsite] = useState(''); // hidden trap for bots
  const [message, setMessage] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (!token) return;
    getSupabase().schema('public').rpc('project_form_get', { p_token: token })
      .then(({ data, error }) => { if (error || !data) setState('missing'); else { setForm(data); setState('ok'); } });
  }, [token]);

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (busy) return;
    setBusy(true); setMessage('');
    const { data, error } = await getSupabase().schema('public').rpc('project_form_submit', { p_token: token, p_data: values, p_name: name, p_website: website });
    setBusy(false);
    if (error || !data) setMessage('Something went wrong. Please try again.');
    else if (data.success) setState('sent');
    else setMessage(data.message || 'Something went wrong. Please try again.');
  };
  const set = (key: string, v: string) => setValues({ ...values, [key]: v });

  return (
    <div className={s.publicShell}>
      <Head><title>{form?.name || 'Request'}</title><meta name="robots" content="noindex" /></Head>
      <main className={s.publicBody}>
        {state === 'loading' && <p style={{ textAlign: 'center' }} aria-busy="true">Loading…</p>}
        {state === 'missing' && <div className="card"><p style={{ margin: 0, textAlign: 'center' }}>This form is not available. Ask your contact for a new link.</p></div>}
        {state === 'sent' && <div className="card" role="status"><h1>Thank you</h1><p>Your request was sent to the team.</p></div>}
        {state === 'ok' && form && (
          <form className="card stack" onSubmit={submit}>
            <h1 style={{ margin: 0 }}>{form.name}</h1>
            {form.description && <p className="muted" style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{form.description}</p>}
            <label>Your name<input maxLength={200} value={name} onChange={(e) => setName(e.target.value)} /></label>
            <label>Title<input required maxLength={300} value={values.title || ''} onChange={(e) => set('title', e.target.value)} /></label>
            <label>Details<textarea rows={4} maxLength={5000} value={values.description || ''} onChange={(e) => set('description', e.target.value)} /></label>
            {form.fields.map((f: any) => (
              <label key={f.key}>{f.label}{f.required ? ' *' : ''}
                {f.type === 'dropdown' ? (
                  <select required={f.required} value={values[f.key] || ''} onChange={(e) => set(f.key, e.target.value)}>
                    <option value="">Choose</option>{f.options.map((o: string) => <option key={o} value={o}>{o}</option>)}
                  </select>
                ) : <input type={f.type === 'number' ? 'number' : 'text'} step="any" required={f.required} maxLength={2000} value={values[f.key] || ''} onChange={(e) => set(f.key, e.target.value)} />}
              </label>
            ))}
            {form.ask_priority && <label>Priority<select value={values.priority || 'normal'} onChange={(e) => set('priority', e.target.value)}>
              <option value="low">Low</option><option value="normal">Normal</option><option value="high">High</option><option value="urgent">Urgent</option></select></label>}
            {form.ask_due && <label>Needed by<input type="date" value={values.due_date || ''} onChange={(e) => set('due_date', e.target.value)} /></label>}
            <div style={{ position: 'absolute', left: -9999, height: 0, overflow: 'hidden' }} aria-hidden="true">
              <label>Leave this empty<input tabIndex={-1} autoComplete="off" value={website} onChange={(e) => setWebsite(e.target.value)} /></label>
            </div>
            {message && <p role="alert" style={{ color: 'var(--danger)', margin: 0 }}>{message}</p>}
            <button type="submit" disabled={busy}>{busy ? 'Sending…' : 'Send request'}</button>
          </form>
        )}
      </main>
    </div>
  );
}
