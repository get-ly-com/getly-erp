import EngagementNav from '@/components/EngagementNav';
import Head from 'next/head';
import Link from 'next/link';

export default function Contacts() {
  return (
    <>
      <Head>
        <title>Contacts • Engagement • Get-ly</title>
      </Head>
      <EngagementNav />

      <div className="page">
        <div className="page-header">
          <h1>Contacts</h1>
          <div className="actions">
            <Link href="/saas/engagement/contacts/import" className="btn-secondary">
              Import CSV
            </Link>
            <Link href="/saas/engagement/contacts/new" className="btn-primary">
              Add Contact
            </Link>
          </div>
        </div>

        <div className="empty-state">
          <h2>No contacts yet</h2>
          <p>Import contacts from CSV or add them manually to start running campaigns.</p>
          <Link href="/saas/engagement/contacts/import" className="btn-primary">
            Import CSV
          </Link>
        </div>

        <style jsx>{`
          .page {
            max-width: 1200px;
            margin: 0 auto;
            padding: 2rem;
          }

          .page-header {
            display: flex;
            justify-content: space-between;
            align-items: center;
            margin-bottom: 2rem;
          }

          h1 {
            font-size: 1.5rem;
          }

          .actions {
            display: flex;
            gap: 1rem;
          }

          .btn-primary, .btn-secondary {
            padding: 0.5rem 1rem;
            border-radius: 4px;
            text-decoration: none;
            cursor: pointer;
            border: none;
            font-size: 0.875rem;
          }

          .btn-primary {
            background: #000;
            color: white;
          }

          .btn-secondary {
            background: #f0f0f0;
            color: #000;
            border: 1px solid #ddd;
          }

          .empty-state {
            text-align: center;
            padding: 3rem;
            background: #f9f9f9;
            border-radius: 8px;
          }

          .empty-state h2 {
            margin-top: 0;
          }

          .empty-state p {
            color: #666;
            margin-bottom: 1.5rem;
          }
        `}</style>
      </div>
    </>
  );
}
