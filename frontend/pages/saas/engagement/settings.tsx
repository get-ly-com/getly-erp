import EngagementNav from '@/components/EngagementNav';
import Head from 'next/head';

export default function EngagementSettings() {
  return (
    <>
      <Head>
        <title>Settings • Engagement • Get-ly</title>
      </Head>
      <EngagementNav />

      <div className="page">
        <h1>Engagement Settings</h1>

        <div className="settings-section">
          <h2>WhatsApp Integration</h2>
          <p className="section-subtitle">Connect your WhatsApp Business Account to send real campaigns</p>

          <div className="info-box">
            <h3>Currently in Test Mode</h3>
            <p>Campaigns are simulated. No real WhatsApp messages are sent.</p>
            <p>To enable real WhatsApp messaging:</p>
            <ol>
              <li>Create a Meta app with WhatsApp support</li>
              <li>Get your Phone Number ID, Business Account ID, and Access Token</li>
              <li>Enter them below (tokens are encrypted)</li>
              <li>Set up the webhook URL in Meta's app settings</li>
            </ol>
          </div>

          <div className="form-section">
            <label>
              <span>Phone Number ID</span>
              <input type="text" placeholder="Enter your WhatsApp Phone Number ID" disabled />
            </label>

            <label>
              <span>Access Token</span>
              <input type="password" placeholder="Enter your WhatsApp Access Token" disabled />
            </label>

            <label>
              <span>Webhook Verify Token</span>
              <input type="text" placeholder="Webhook verify token" disabled />
            </label>
          </div>
        </div>

        <div className="settings-section">
          <h2>Billing</h2>
          <div className="form-section">
            <label>
              <span>Currency</span>
              <select disabled>
                <option>USD</option>
              </select>
            </label>

            <label>
              <span>Marketing Message Rate (per message)</span>
              <input type="number" placeholder="0.00" disabled />
            </label>

            <label>
              <span>Utility Message Rate (per message)</span>
              <input type="number" placeholder="0.00" disabled />
            </label>
          </div>
        </div>

        <div className="settings-section">
          <h2>API Keys</h2>
          <p className="section-subtitle">Create API keys to record orders from your system</p>
          <button className="btn-secondary" disabled>Create API Key</button>
          <div className="info-box">
            <p>No API keys yet. Create one to start sending orders to attribution.</p>
          </div>
        </div>

        <style jsx>{`
          .page {
            max-width: 800px;
            margin: 0 auto;
            padding: 2rem;
          }

          h1 {
            font-size: 1.5rem;
            margin-bottom: 2rem;
          }

          .settings-section {
            margin-bottom: 3rem;
            background: white;
            border: 1px solid #e0e0e0;
            border-radius: 8px;
            padding: 2rem;
          }

          h2 {
            font-size: 1.125rem;
            margin-top: 0;
          }

          .section-subtitle {
            color: #666;
            font-size: 0.875rem;
            margin-bottom: 1rem;
          }

          .info-box {
            background: #f9f9f9;
            border-left: 4px solid #000;
            padding: 1rem;
            margin-bottom: 1.5rem;
            border-radius: 4px;
          }

          .info-box h3 {
            margin-top: 0;
          }

          .info-box p {
            color: #666;
            margin: 0.5rem 0;
          }

          .info-box ol {
            margin: 0.5rem 0;
            padding-left: 1.5rem;
          }

          .form-section {
            display: flex;
            flex-direction: column;
            gap: 1rem;
          }

          label {
            display: flex;
            flex-direction: column;
            gap: 0.5rem;
          }

          label span {
            font-weight: 500;
            font-size: 0.875rem;
          }

          input, select {
            padding: 0.5rem;
            border: 1px solid #ddd;
            border-radius: 4px;
            font-size: 0.875rem;
          }

          input:disabled, select:disabled {
            background: #f5f5f5;
            color: #999;
          }

          .btn-secondary {
            background: #f0f0f0;
            color: #000;
            border: 1px solid #ddd;
            padding: 0.5rem 1rem;
            border-radius: 4px;
            cursor: pointer;
            font-size: 0.875rem;
          }

          .btn-secondary:disabled {
            opacity: 0.5;
            cursor: not-allowed;
          }
        `}</style>
      </div>
    </>
  );
}
