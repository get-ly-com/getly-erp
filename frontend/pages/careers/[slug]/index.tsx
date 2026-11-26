import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { WORK_MODES, WORK_TYPES } from '@/lib/people';
import { getSupabase } from '@/lib/supabase';
import p from '@/styles/public.module.css';

// Public, so it can be linked from a company's own website. No sign-in, no company choice.
export default function CareersPage() {
  const router = useRouter();
  const slug = typeof router.query.slug === 'string' ? router.query.slug : '';
  const [page, setPage] = useState<any>(null);
  const [missing, setMissing] = useState(false);

  useEffect(() => {
    if (!slug) return;
    getSupabase().schema('workforce').rpc('careers_page', { p_slug: slug }).then(({ data, error }) => {
      if (error || !data) setMissing(true);
      else setPage(data);
    });
  }, [slug]);

  return (
    <div className={p.page}>
      <Head><title>{page ? `Jobs at ${page.company}` : 'Careers'}</title></Head>
      <div className={p.wrap} style={{ maxWidth: 760 }}>
        {missing && (
          <div className={`${p.panel} ${p.message}`}>
            <div className="empty-state is-compact">
              <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="team" size={20} /></div>
              <h3>This careers page is not available</h3>
              <p>The link may have changed. Please check the company&apos;s website.</p>
            </div>
          </div>
        )}
        {!missing && !page && (
          <div className={p.panel} role="status" aria-label="Loading">
            <div className={p.formHead}><Skeleton width="50%" height={28} /><Skeleton width="80%" /></div>
            <div className={p.formBody} style={{ display: 'grid', gap: 12 }}>{[0, 1, 2].map((n) => <Skeleton key={n} height={64} radius={12} />)}</div>
          </div>
        )}
        {page && (
          <>
            <div className={p.brand}>
              <div className={p.logo} aria-hidden="true">{page.company.trim().charAt(0).toUpperCase()}</div>
              <div>
                <div className={p.brandName}>{page.company}</div>
                <div className={p.brandLine}>Careers</div>
              </div>
            </div>
            <div className={p.panel}>
              <div className={p.formHead}>
                <h1>Work with us</h1>
                {page.intro && <p>{page.intro}</p>}
              </div>
              <div className={p.formBody}>
                {page.jobs.length === 0 ? (
                  <p className="muted">There are no open jobs right now. Please check again soon.</p>
                ) : (
                  <div className={p.services}>
                    {page.jobs.map((job: any) => (
                      <Link key={job.id} href={`/careers/${slug}/${job.id}`} className={`button ${p.service}`}>
                        <strong>{job.title}</strong>
                        <span>{[job.department, job.location, WORK_TYPES[job.employment_type], WORK_MODES[job.work_mode]].filter(Boolean).join(' · ')}</span>
                        {job.salary_text && <small>{job.salary_text}</small>}
                        <Icon name="external" size={16} />
                      </Link>
                    ))}
                  </div>
                )}
              </div>
            </div>
            <div className={p.foot}>{page.jobs.length} open {page.jobs.length === 1 ? 'job' : 'jobs'}</div>
          </>
        )}
      </div>
    </div>
  );
}
