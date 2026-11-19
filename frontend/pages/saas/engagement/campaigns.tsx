import EngagementNav from '@/components/EngagementNav';
import Head from 'next/head';
import Link from 'next/link';

export default function Campaigns() {
  return (
    <>
      <Head>
        <title>Campaigns • Engagement • Get-ly</title>
      </Head>
      <EngagementNav />

      <div className="page">
        <div className="page-header">
          <h1>Campaigns</h1>
          <Link href="/saas/engagement/campaigns/new" className="btn-primary">
            New Campaign
          </Link>
        </div>

        <div className="empty-state">
          <h2>No campaigns yet</h2>
          <p>Create your first WhatsApp campaign to start engaging with customers.</p>
          <Link href="/saas/engagement/campaigns/new" className="btn-primary">
            Create Campaign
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

          .btn-primary {
            background: #000;
            color: white;
            padding: 0.5rem 1rem;
            border-radius: 4px;
            text-decoration: none;
            cursor: pointer;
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
