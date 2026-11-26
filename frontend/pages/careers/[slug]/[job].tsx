import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { WORK_MODES, WORK_TYPES, safeFileName } from '@/lib/people';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/public.module.css';

const CV_TYPES = ['application/pdf', 'application/msword', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'];
const MAX_BYTES = 5 * 1024 * 1024;

// The public job page with its application form
export default function CareersJob() {
  const router = useRouter();
  const slug = typeof router.query.slug === 'string' ? router.query.slug : '';
  const jobId = typeof router.query.job === 'string' ? router.query.job : '';
  const [job, setJob] = useState<any>(null);
  const [missing, setMissing] = useState(false);
  const [form, setForm] = useState({ full_name: '', email: '', phone: '', cv_url: '', cover_note: '', website: '' });
  const [file, setFile] = useState<File | null>(null);
  const [done, setDone] = useState<{ note?: string } | null>(null);
  const [error, setError] = useState('');
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });

  useEffect(() => {
    if (!slug || !jobId) return;
    if (!/^[0-9a-f-]{36}$/i.test(jobId)) {
      setMissing(true);
      return;
    }
    getSupabase().schema('workforce').rpc('careers_job', { p_slug: slug, p_job: jobId }).then(({ data, error: failure }) => {
      if (failure || !data) setMissing(true);
      else setJob(data);
    });
  }, [slug, jobId]);

  const pickFile = (picked: File | null) => {
    setError('');
    if (picked && !CV_TYPES.includes(picked.type)) {
      setError('Your CV must be a PDF or Word document.');
      setFile(null);
      return;
    }
    if (picked && picked.size > MAX_BYTES) {
      setError('Your CV must be 5 MB or smaller.');
      setFile(null);
      return;
    }
    setFile(picked);
  };

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setError('');
      const supabase = getSupabase();
      const { data, error: failure } = await supabase.schema('workforce').rpc('careers_apply', { p_slug: slug, p_job: jobId, p_data: form });
      if (failure || !data) {
        setError(failure?.message || 'Something went wrong. Please try again.');
        return;
      }
      let note: string | undefined;
      if (file) {
        const path = `careers/${data.tenant}/${data.applicant}/${data.upload_token}-${safeFileName(file.name)}`;
        const upload = await supabase.storage.from('hr-documents').upload(path, file, { contentType: file.type, upsert: false });
        if (upload.error) {
          note = 'Your application was sent, but your CV did not upload. You can send it when they get in touch.';
        } else {
          const attach = await supabase.schema('workforce').rpc('careers_attach_cv', {
            p_applicant: data.applicant, p_token: data.upload_token, p_path: path, p_name: file.name
          });
          if (attach.error) note = attach.error.message;
        }
      }
      setDone({ note });
    });
  };

  return (
    <div className={p.page}>
      <Head><title>{job ? `${job.title} at ${job.company}` : 'Job'}</title></Head>
      <div className={p.wrap} style={{ maxWidth: 760 }}>
        {missing && (
          <div className={`${p.panel} ${p.message}`}>
            <div className="empty-state is-compact">
              <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="team" size={20} /></div>
              <h3>This job is no longer open</h3>
              <p>{slug ? <Link href={`/careers/${slug}`}>See the jobs that are open</Link> : 'Please check the company\'s website.'}</p>
            </div>
          </div>
        )}
        {!missing && !job && (
          <div className={p.panel} role="status" aria-label="Loading">
            <div className={p.formHead}><Skeleton width="60%" height={28} /><Skeleton width="40%" /></div>
            <div className={p.formBody}><Skeleton height={120} radius={12} /></div>
          </div>
        )}
        {job && done && (
          <div className={p.panel}>
            <div className={p.done}>
              <div className={p.tick} aria-hidden="true"><svg viewBox="0 0 24 24"><path d="M5 12.5l4.5 4.5L19 7.5" /></svg></div>
              <h1>Application sent</h1>
              <p>Thanks for applying for {job.title}. {job.company} will be in touch.</p>
              {done.note && <div className={p.keep}>{done.note}</div>}
              <Link className="button" href={`/careers/${slug}`}>See other jobs</Link>
            </div>
          </div>
        )}
        {job && !done && (
          <>
            <div className={p.brand}>
              <div className={p.logo} aria-hidden="true">{job.company.trim().charAt(0).toUpperCase()}</div>
              <div>
                <div className={p.brandName}>{job.company}</div>
                <div className={p.brandLine}><Link href={`/careers/${slug}`}>All jobs</Link></div>
              </div>
            </div>
            <div className={p.panel}>
              <div className={p.formHead}>
                <h1>{job.title}</h1>
                <p>{[job.department, job.location, WORK_TYPES[job.employment_type], WORK_MODES[job.work_mode], job.salary_text].filter(Boolean).join(' · ')}</p>
              </div>
              <div className={p.formBody} style={{ display: 'grid', gap: 20 }}>
                {job.description && <p style={{ whiteSpace: 'pre-wrap', margin: 0, lineHeight: 1.6 }}>{job.description}</p>}
                <form onSubmit={submit} className={p.form} style={{ borderTop: '1px solid var(--border)', paddingTop: 20 }}>
                  <h2 style={{ margin: 0 }}>Apply</h2>
                  <label>Your name<input required maxLength={200} autoComplete="name" value={form.full_name} onChange={(e) => set('full_name', e.target.value)} /></label>
                  <div className="form-grid">
                    <label>Email<input type="email" required maxLength={254} autoComplete="email" value={form.email} onChange={(e) => set('email', e.target.value)} /></label>
                    <label>Phone<input maxLength={40} autoComplete="tel" inputMode="tel" value={form.phone} onChange={(e) => set('phone', e.target.value)} /></label>
                  </div>
                  <label>Your CV (PDF or Word, up to 5 MB)
                    <input type="file" accept=".pdf,.doc,.docx,application/pdf" onChange={(e) => pickFile(e.target.files?.[0] || null)} />
                  </label>
                  <label>Or a link to your CV or profile<input type="url" maxLength={500} placeholder="https://" value={form.cv_url} onChange={(e) => set('cv_url', e.target.value)} /></label>
                  <label>Why this job?<textarea rows={5} maxLength={4000} value={form.cover_note} onChange={(e) => set('cover_note', e.target.value)} /></label>
                  <label className="trap" aria-hidden="true">Website<input tabIndex={-1} autoComplete="off" value={form.website} onChange={(e) => set('website', e.target.value)} /></label>
                  {error && <p className="error">{error}</p>}
                  <button disabled={busy} className={`primary ${p.payButton}`}>{busy ? 'Sending…' : 'Send application'}</button>
                  <p className="muted small" style={{ margin: 0 }}>{job.company} uses your details only to consider you for this job.</p>
                </form>
              </div>
            </div>
          </>
        )}
      </div>
    </div>
  );
}
