import { useRouter } from 'next/router';
import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { formatDate, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/people.module.css';

export default function CertificatePage() {
  return <AppShell><CertificateApp /></AppShell>;
}

function CertificateApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const [cert, setCert] = useState<any>(null);
  const [error, setError] = useState('');

  const load = () => { if (id) { setError(''); rpc('learning', 'certificate', { p_certificate: id }).then(setCert).catch((err) => setError(err.message)); } };
  useEffect(() => { load(); }, [id]);

  const expired = cert?.expires_on && cert.expires_on < new Date().toISOString().slice(0, 10);

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head no-print">
        <div>
          <h1>Certificate</h1>
          {cert && <p className="muted">{cert.person}, {cert.course}</p>}
        </div>
        {cert && <button className="always" onClick={() => window.print()}><Icon name="import" size={15} /> Print or save as PDF</button>}
      </div>
      {error && <ErrorNotice message={error} onRetry={() => load()} />}
      {cert && (expired || cert.superseded) && (
        <p className="notice no-print">{cert.superseded ? 'A newer certificate has been issued for this course.' : `This certificate expired on ${formatDate(cert.expires_on)}.`}</p>
      )}
      {!cert && !error ? <div className="card"><Skeleton height={320} radius={16} /></div> : cert && (
        <article className={s.certificate} aria-label="Certificate">
          <div className={s.certLabel}>{cert.company}</div>
          <h1>Certificate of completion</h1>
          <div className="muted">This is to confirm that</div>
          <div className={s.who}>{cert.person}</div>
          <div className="muted">has completed</div>
          <div style={{ fontSize: 'var(--text-xl)', fontWeight: 600 }}>{cert.course}</div>
          <div className="muted" style={{ marginTop: 16 }}>
            Issued {formatDate(cert.issued_on)}
            {cert.expires_on ? `, valid until ${formatDate(cert.expires_on)}` : ''}
            {cert.score !== null && cert.score !== undefined ? `, score ${cert.score}%` : ''}
          </div>
          <div className={s.certLabel}>Certificate {cert.number}</div>
        </article>
      )}
    </div>
  );
}
