import Head from 'next/head';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import EngagementNav from '@/components/EngagementNav';

// Engagement (Phase 5: landing pages, forms, AI copy) is not switched on yet: its tables
// (migrations 420 and 421) aren't applied, so its APIs answer 503. WhatsApp, SMS and email
// campaigns already run in Marketing, so this page points there instead of showing empty numbers.
export default function EngagementDashboard() {
  return (
    <AppShell>
      <Head><title>Engagement • Get-ly</title></Head>
      <div className="page">
        <div className="page-head">
          <div>
            <h1>Engagement</h1>
            <p className="muted">Landing pages, forms and AI-written copy for your campaigns.</p>
          </div>
        </div>
        <EngagementNav />
        <div className="card empty-state">
          <h3>Coming soon</h3>
          <p>Landing pages and lead forms are being finished. Your WhatsApp, SMS and email campaigns already run in Marketing.</p>
          <Link className="button primary" href="/dashboard/marketing">Open Marketing</Link>
        </div>
      </div>
    </AppShell>
  );
}
