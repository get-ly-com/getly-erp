import { useQuery } from '@supabase-js/auth-helpers-react';
import EngagementNav from '@/components/EngagementNav';
import Head from 'next/head';

export default function EngagementDashboard() {
  const { data: campaigns = [], isLoading } = useQuery(['engagement_campaigns']);
  const { data: contacts = [] } = useQuery(['engagement_contacts']);
  const { data: orders = [] } = useQuery(['engagement_orders']);

  const totalRevenue = orders.reduce((sum, order) => sum + (order.amount_minor || 0), 0) / 100;
  const sentCampaigns = campaigns.filter(c => c.status === 'sent').length;
  const totalContacts = contacts.length;

  return (
    <>
      <Head>
        <title>Engagement • Get-ly</title>
      </Head>
      <EngagementNav />

      <div className="engagement-dashboard">
        <h1>Customer Engagement</h1>
        <p className="subtitle">WhatsApp campaigns, contact management, and revenue attribution</p>

        <div className="metrics-grid">
          <div className="metric-card">
            <h3>Campaigns</h3>
            <div className="metric-value">{campaigns.length}</div>
            <div className="metric-detail">{sentCampaigns} sent</div>
          </div>

          <div className="metric-card">
            <h3>Contacts</h3>
            <div className="metric-value">{totalContacts}</div>
            <div className="metric-detail">
              {contacts.filter(c => c.consent_status === 'opted_in').length} opted in
            </div>
          </div>

          <div className="metric-card">
            <h3>Revenue Attributed</h3>
            <div className="metric-value">${totalRevenue.toFixed(2)}</div>
            <div className="metric-detail">{orders.length} orders</div>
          </div>
        </div>

        <div className="quick-actions">
          <h2>Quick Actions</h2>
          <div className="action-buttons">
            <a href="/saas/engagement/campaigns/new" className="btn btn-primary">
              Create Campaign
            </a>
            <a href="/saas/engagement/contacts" className="btn btn-secondary">
              Manage Contacts
            </a>
            <a href="/saas/engagement/templates" className="btn btn-secondary">
              Create Template
            </a>
            <a href="/saas/engagement/settings" className="btn btn-secondary">
              Settings
            </a>
          </div>
        </div>

        <div className="info-box">
          <h3>Welcome to Engagement</h3>
          <p>
            Run WhatsApp campaigns to your contacts, track delivery and reads, and attribute revenue to each campaign.
            Start by creating contacts, then build templates, and finally launch campaigns.
          </p>
        </div>

        <style jsx>{`
          .engagement-dashboard {
            max-width: 1200px;
            margin: 0 auto;
            padding: 2rem;
          }

          h1 {
            font-size: 2rem;
            margin-bottom: 0.5rem;
          }

          .subtitle {
            color: #666;
            margin-bottom: 2rem;
          }

          .metrics-grid {
            display: grid;
            grid-template-columns: repeat(auto-fit, minmax(250px, 1fr));
            gap: 1rem;
            margin-bottom: 2rem;
          }

          .metric-card {
            background: white;
            border: 1px solid #e0e0e0;
            border-radius: 8px;
            padding: 1.5rem;
          }

          .metric-card h3 {
            font-size: 0.875rem;
            color: #666;
            margin-bottom: 0.5rem;
          }

          .metric-value {
            font-size: 2rem;
            font-weight: bold;
            margin-bottom: 0.5rem;
          }

          .metric-detail {
            font-size: 0.875rem;
            color: #999;
          }

          .quick-actions {
            background: white;
            border: 1px solid #e0e0e0;
            border-radius: 8px;
            padding: 2rem;
            margin-bottom: 2rem;
          }

          .quick-actions h2 {
            font-size: 1.25rem;
            margin-bottom: 1rem;
          }

          .action-buttons {
            display: flex;
            gap: 1rem;
            flex-wrap: wrap;
          }

          .btn {
            padding: 0.5rem 1rem;
            border-radius: 4px;
            text-decoration: none;
            font-size: 0.875rem;
            cursor: pointer;
            border: none;
            transition: all 0.2s;
          }

          .btn-primary {
            background: #000;
            color: white;
          }

          .btn-primary:hover {
            background: #333;
          }

          .btn-secondary {
            background: #f0f0f0;
            color: #000;
            border: 1px solid #ddd;
          }

          .btn-secondary:hover {
            background: #e0e0e0;
          }

          .info-box {
            background: #f9f9f9;
            border-left: 4px solid #000;
            padding: 1.5rem;
            border-radius: 4px;
          }

          .info-box h3 {
            margin-top: 0;
          }

          .info-box p {
            color: #666;
            line-height: 1.6;
          }
        `}</style>
      </div>
    </>
  );
}
