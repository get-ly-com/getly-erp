import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import styles from '@/styles/core.module.css';

// Public application form a school puts on its website. No account needed; the link identifies the school.
type Form = { school: string; is_open: boolean; intro: string | null; grades: string[] };

export default function ApplyPage() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [form, setForm] = useState<Form | null>(null);
  const [error, setError] = useState('');
  const [data, setData] = useState<Record<string, string>>({});
  const [sending, setSending] = useState(false);
  const [done, setDone] = useState<{ number: number } | null>(null);

  useEffect(() => {
    if (!token) return;
    getSupabase().rpc('school_admission_form', { p_token: token }).then(({ data: d, error: e }) => (e ? setError(e.message) : setForm(d as Form)));
  }, [token]);

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setSending(true); setError('');
    const { data: d, error: err } = await getSupabase().rpc('school_apply', { p_token: token, p_data: data });
    setSending(false);
    if (err) setError(err.message); else setDone(d as { number: number });
  };
  const field = (k: string, label: string, props: Record<string, any> = {}) => (
    <label>{label}<input value={data[k] || ''} onChange={(e) => setData({ ...data, [k]: e.target.value })} {...props} /></label>
  );

  return (
    <main className={styles.portal}>
      <Head><title>{form ? `Apply to ${form.school}` : 'School application'}</title><meta name="robots" content="noindex" /></Head>
      {!form && !error && <p className="muted">Loading…</p>}
      {!form && error && <div className="card"><h1>This link doesn’t work</h1><p className="muted">{error}. Please ask the school for the right link.</p></div>}
      {form && done && <div className="card stack"><h1>Thank you</h1><p>Your application number is <strong>{done.number}</strong>. {form.school} will contact you about the next step, which may be an entrance test.</p></div>}
      {form && !done && (
        <form className="card stack" onSubmit={submit}>
          <p className="muted small">{form.school}</p>
          <h1>Apply for a place</h1>
          {form.intro && <p>{form.intro}</p>}
          {!form.is_open ? <p>Admissions are closed at the moment. Please check again later.</p> : (
            <>
              <h2>The child</h2>
              <div className="form-grid">
                {field('child_name', 'Full name', { required: true })}
                {field('date_of_birth', 'Date of birth', { type: 'date' })}
                {form.grades.length > 0 ? (
                  <label>Applying for<select value={data.applying_for || ''} onChange={(e) => setData({ ...data, applying_for: e.target.value })}><option value="">Choose</option>{form.grades.map((g) => <option key={g}>{g}</option>)}</select></label>
                ) : field('applying_for', 'Applying for (class or year)')}
                {field('previous_school', 'Current or last school')}
              </div>
              <h2>You</h2>
              <div className="form-grid">
                {field('parent_name', 'Your name', { required: true })}
                {field('email', 'Email', { type: 'email' })}
                {field('phone', 'Phone', { type: 'tel' })}
                {field('address', 'Address')}
              </div>
              <label>Anything the school should know<textarea rows={3} value={data.notes || ''} onChange={(e) => setData({ ...data, notes: e.target.value })} /></label>
              {error && <p className="error">{error}</p>}
              <div className="actions"><button className="primary" disabled={sending}>{sending ? 'Sending…' : 'Send application'}</button></div>
              <p className="muted small">The school uses these details only to handle this application.</p>
            </>
          )}
        </form>
      )}
    </main>
  );
}
