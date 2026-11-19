import EngagementNav from '@/components/EngagementNav';
import Head from 'next/head';

export default function Messages() {
  return (
    <>
      <Head>
        <title>Messages • Engagement • Get-ly</title>
      </Head>
      <EngagementNav />

      <div className="page">
        <h1>Message Delivery</h1>

        <div className="empty-state">
          <h2>No messages sent yet</h2>
          <p>Messages from your campaigns will appear here with delivery status, read receipts, and tracking data.</p>
        </div>

        <style jsx>{`
          .page {
            max-width: 1200px;
            margin: 0 auto;
            padding: 2rem;
          }

          h1 {
            font-size: 1.5rem;
            margin-bottom: 2rem;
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
          }
        `}</style>
      </div>
    </>
  );
}
