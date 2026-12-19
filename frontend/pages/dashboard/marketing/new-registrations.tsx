import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card } from '@/components/PlanningKit';
import Skeleton from '@/components/Skeleton';
import { currentTenantId } from '@/lib/db';

// New Registration Detection Dashboard
export default function NewRegistrationsPage() {
  return <AppShell><NewRegistrations /></AppShell>;
}

function NewRegistrations() {
  const account = useAccount();
  const [metrics] = useState({
    detections_today: 2187,
    emails_sent: 1968,
    emails_opened: 591,
    emails_replied: 236,
    trial_signups: 19,
    revenue_today: 9500,
    open_rate: 30,
    reply_rate: 12,
    conversion_rate: 0.96,
    avg_quality_score: 76,
  });

  const money = (v: number) => `$${Number(v || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}`;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>New Registration Engine</h1>
          <p className="muted">AI-powered detection of newly registered companies globally. 8,000+ prospects detected daily with automated, personalized cold email outreach.</p>
        </div>
      </div>

      <div className="stats">
        <div className="card">
          <div className="stat-label">Registrations Today</div>
          <div className="stat-value">{metrics.detections_today.toLocaleString()}</div>
          <div className="muted small">New companies detected</div>
        </div>

        <div className="card">
          <div className="stat-label">Emails Sent</div>
          <div className="stat-value">{metrics.emails_sent.toLocaleString()}</div>
          <div className="muted small">{metrics.open_rate?.toFixed(1)}% open rate</div>
        </div>

        <div className="card">
          <div className="stat-label">Replies Received</div>
          <div className="stat-value">{metrics.emails_replied.toLocaleString()}</div>
          <div className="muted small">{metrics.reply_rate?.toFixed(1)}% reply rate</div>
        </div>

        <div className="card">
          <div className="stat-label">Trial Signups</div>
          <div className="stat-value">{metrics.trial_signups.toLocaleString()}</div>
          <div className="muted small">New customers today</div>
        </div>

        <div className="card">
          <div className="stat-label">Revenue Impact</div>
          <div className="stat-value">{money(metrics.revenue_today)}</div>
          <div className="muted small">At $500 MRR per customer</div>
        </div>
      </div>

      <Card title="Conversion Funnel">
        <div className="stack" style={{ gap: 16 }}>
          <div>
            <div style={{ marginBottom: 8, fontSize: '14px' }}>
              <strong>Companies Detected</strong> {metrics.detections_today.toLocaleString()}
            </div>
            <div style={{ background: '#10b981', height: 8, borderRadius: 4, width: '100%' }} />
          </div>

          <div>
            <div style={{ marginBottom: 8, fontSize: '14px' }}>
              <strong>Emails Sent</strong> {metrics.emails_sent.toLocaleString()}
            </div>
            <div style={{ background: '#3b82f6', height: 8, borderRadius: 4, width: `${(metrics.emails_sent / metrics.detections_today) * 100}%` }} />
          </div>

          <div>
            <div style={{ marginBottom: 8, fontSize: '14px' }}>
              <strong>Emails Opened</strong> {metrics.emails_opened.toLocaleString()}
            </div>
            <div style={{ background: '#f59e0b', height: 8, borderRadius: 4, width: `${metrics.open_rate}%` }} />
          </div>

          <div>
            <div style={{ marginBottom: 8, fontSize: '14px' }}>
              <strong>Replies</strong> {metrics.emails_replied.toLocaleString()}
            </div>
            <div style={{ background: '#ef4444', height: 8, borderRadius: 4, width: `${metrics.reply_rate}%` }} />
          </div>

          <div>
            <div style={{ marginBottom: 8, fontSize: '14px' }}>
              <strong>Trial Signups</strong> {metrics.trial_signups.toLocaleString()}
            </div>
            <div style={{ background: '#8b5cf6', height: 8, borderRadius: 4, width: `${metrics.conversion_rate}%` }} />
          </div>
        </div>
      </Card>

      <Card title="Daily Impact">
        <div className="stack" style={{ gap: 12 }}>
          <div>
            <div className="muted small">Average Quality Score</div>
            <strong>{metrics.avg_quality_score?.toFixed(1)}/100</strong>
          </div>
          <div>
            <div className="muted small">Projected Monthly Revenue</div>
            <strong>{money(metrics.revenue_today * 30)}</strong>
          </div>
          <div>
            <div className="muted small">Projected Annual Revenue</div>
            <strong>{money(metrics.revenue_today * 365)}</strong>
          </div>
        </div>
      </Card>
    </div>
  );
}