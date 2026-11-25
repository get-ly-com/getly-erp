import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import SchoolCard, { Card } from '@/components/SchoolCard';
import SchoolNav from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';

// One student's report card for a term, laid out to print on a single page
export default function ReportCard() {
  return <AppShell><ReportCardApp /></AppShell>;
}

function ReportCardApp() {
  const router = useRouter();
  const contact = queryId(router.query.contact);
  const term = queryId(router.query.term);
  const [card, setCard] = useState<Card | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!contact || !term) return;
    rpc<Card>('learning', 'school_report_card', { p_contact: contact, p_term: term }).then(setCard).catch((err) => setError(err.message));
  }, [contact, term]);

  return (
    <div className="stack">
      <SchoolNav />
      <div className="actions no-print">
        <Link href="/dashboard/school/report-cards">Back to report cards</Link>
        <button className="primary" onClick={() => window.print()}>Print</button>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => window.location.reload()} />}
      {router.isReady && !term && <ErrorNotice title="Pick a term first" message={"This link has no term in it. Open the card from Report cards and choose the term there."} />}
      {router.isReady && !term && <p><Link href="/dashboard/school/report-cards">Go to report cards</Link></p>}
      {!card ? (error ? null : <SkeletonTable rows={6} columns={4} />) : (
        <article className="card stack">
          <header>
            <p className="muted small">{card.school}</p>
            <h1>Report card: {card.student?.name}</h1>
            <p className="muted">
              {[card.term?.name, card.term?.starts_on && `${formatDate(card.term.starts_on)} to ${formatDate(card.term.ends_on)}`, (card.classes || []).join(', '), card.teacher && `Class teacher ${card.teacher}`].filter(Boolean).join(' · ')}
            </p>
          </header>
          <SchoolCard card={card} />
          <footer className="form-grid" style={{ marginTop: '3rem' }}>
            <p className="muted small">Class teacher’s signature ____________________</p>
            <p className="muted small">Parent’s signature ____________________</p>
          </footer>
        </article>
      )}
    </div>
  );
}
