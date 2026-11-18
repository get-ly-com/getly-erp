import Head from 'next/head';
import Link from 'next/link';

export default function Home() {
  return (
    <>
      <Head>
        <title>Get-ly - The Trillion Dollar Business OS</title>
        <meta name="description" content="One platform. 46 industries. 214 countries. Unified operations for enterprise scale." />
        <link rel="icon" href="/favicon.ico" />
        <link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Crimson+Text:wght@400;600;700&family=Inter:wght@300;400;500;600;700&family=Syne:wght@600;700&display=swap" />
      </Head>

      <style jsx global>{`
        * { margin: 0; padding: 0; box-sizing: border-box; }
        :root {
          --dark: #0a0e27;
          --light: #ffffff;
          --accent: #0969da;
          --accent-bright: #3b82f6;
          --text: #1f2937;
          --text-muted: #6b7280;
          --bg-light: #f9fafb;
          --border: #e5e7eb;
        }
        html, body { font-family: 'Inter', system-ui, sans-serif; color: var(--text); background: var(--light); scroll-behavior: smooth; }

        .hero {
          background: linear-gradient(135deg, var(--dark) 0%, #1a1f3a 50%, #0f1629 100%);
          color: var(--light);
          padding: 120px 20px;
          text-align: center;
          position: relative;
          overflow: hidden;
        }
        .hero::before {
          content: '';
          position: absolute;
          top: -50%;
          right: -10%;
          width: 500px;
          height: 500px;
          background: radial-gradient(circle, rgba(9, 105, 218, 0.15) 0%, transparent 70%);
          border-radius: 50%;
        }
        .hero-content {
          max-width: 900px;
          margin: 0 auto;
          position: relative;
          z-index: 1;
        }
        .hero h1 {
          font-family: 'Crimson Text', serif;
          font-size: 72px;
          font-weight: 700;
          line-height: 1.1;
          margin-bottom: 24px;
          letter-spacing: -2px;
        }
        .hero-subtitle {
          font-size: 24px;
          font-weight: 300;
          margin-bottom: 40px;
          color: rgba(255, 255, 255, 0.9);
          line-height: 1.6;
        }
        .cta-group {
          display: flex;
          gap: 20px;
          justify-content: center;
          flex-wrap: wrap;
          margin-bottom: 80px;
        }
        .btn {
          padding: 16px 40px;
          border-radius: 8px;
          font-size: 16px;
          font-weight: 600;
          cursor: pointer;
          border: none;
          transition: all 0.3s ease;
          text-decoration: none;
          display: inline-block;
        }
        .btn-primary {
          background: linear-gradient(135deg, var(--accent) 0%, var(--accent-bright) 100%);
          color: white;
          box-shadow: 0 20px 40px rgba(9, 105, 218, 0.3);
        }
        .btn-primary:hover {
          transform: translateY(-4px);
          box-shadow: 0 30px 60px rgba(9, 105, 218, 0.4);
        }
        .btn-secondary {
          background: rgba(255, 255, 255, 0.1);
          color: white;
          border: 2px solid rgba(255, 255, 255, 0.3);
          backdrop-filter: blur(10px);
        }
        .btn-secondary:hover {
          background: rgba(255, 255, 255, 0.15);
          border-color: rgba(255, 255, 255, 0.5);
        }
        .stats {
          display: grid;
          grid-template-columns: repeat(auto-fit, minmax(200px, 1fr));
          gap: 40px;
          margin-top: 80px;
          padding-top: 60px;
          border-top: 1px solid rgba(255, 255, 255, 0.1);
        }
        .stat {
          text-align: center;
        }
        .stat-number {
          font-family: 'Syne', sans-serif;
          font-size: 48px;
          font-weight: 700;
          background: linear-gradient(135deg, #60a5fa, #93c5fd);
          -webkit-background-clip: text;
          -webkit-text-fill-color: transparent;
          background-clip: text;
          margin-bottom: 8px;
        }
        .stat-label {
          font-size: 14px;
          color: rgba(255, 255, 255, 0.7);
          text-transform: uppercase;
          letter-spacing: 1px;
        }
        .features {
          padding: 100px 20px;
          background: var(--light);
        }
        .section-header {
          max-width: 800px;
          margin: 0 auto 80px;
          text-align: center;
        }
        .section-header h2 {
          font-family: 'Crimson Text', serif;
          font-size: 56px;
          margin-bottom: 24px;
          color: var(--dark);
        }
        .section-header p {
          font-size: 20px;
          color: var(--text-muted);
          line-height: 1.6;
        }
        .features-grid {
          max-width: 1200px;
          margin: 0 auto;
          display: grid;
          grid-template-columns: repeat(auto-fit, minmax(320px, 1fr));
          gap: 40px;
        }
        .feature-card {
          padding: 40px;
          background: var(--bg-light);
          border: 1px solid var(--border);
          border-radius: 16px;
          transition: all 0.3s ease;
        }
        .feature-card:hover {
          transform: translateY(-8px);
          box-shadow: 0 25px 50px rgba(0, 0, 0, 0.1);
          border-color: var(--accent);
        }
        .feature-icon {
          font-size: 48px;
          margin-bottom: 20px;
        }
        .feature-card h3 {
          font-family: 'Syne', sans-serif;
          font-size: 24px;
          margin-bottom: 16px;
          color: var(--dark);
        }
        .feature-card p {
          color: var(--text-muted);
          line-height: 1.7;
          font-size: 15px;
        }
        .industries {
          padding: 100px 20px;
          background: var(--bg-light);
        }
        .industries-grid {
          max-width: 1200px;
          margin: 0 auto;
          display: grid;
          grid-template-columns: repeat(auto-fit, minmax(140px, 1fr));
          gap: 20px;
        }
        .industry-tag {
          padding: 16px;
          background: var(--light);
          border: 1px solid var(--border);
          border-radius: 8px;
          text-align: center;
          font-size: 14px;
          font-weight: 500;
          transition: all 0.2s ease;
        }
        .industry-tag:hover {
          border-color: var(--accent);
          background: linear-gradient(135deg, rgba(9, 105, 218, 0.05), rgba(59, 130, 246, 0.05));
        }
        .global {
          padding: 100px 20px;
          background: linear-gradient(135deg, #f9fafb 0%, #f3f4f6 100%);
        }
        .global-content {
          max-width: 1200px;
          margin: 0 auto;
          display: grid;
          grid-template-columns: 1fr 1fr;
          gap: 60px;
          align-items: center;
        }
        .global-text h3 {
          font-family: 'Crimson Text', serif;
          font-size: 48px;
          margin-bottom: 24px;
          color: var(--dark);
        }
        .global-text p {
          color: var(--text-muted);
          font-size: 18px;
          line-height: 1.8;
          margin-bottom: 20px;
        }
        .metrics {
          display: grid;
          grid-template-columns: 1fr 1fr;
          gap: 20px;
          margin-top: 40px;
        }
        .metric {
          padding: 20px;
          background: var(--light);
          border-radius: 12px;
          border-left: 4px solid var(--accent);
        }
        .metric-value {
          font-family: 'Syne', sans-serif;
          font-size: 28px;
          font-weight: 700;
          color: var(--accent);
        }
        .metric-label {
          font-size: 14px;
          color: var(--text-muted);
          margin-top: 4px;
        }
        .testimonials {
          padding: 100px 20px;
          background: var(--light);
        }
        .testimonials-grid {
          max-width: 1200px;
          margin: 0 auto;
          display: grid;
          grid-template-columns: repeat(auto-fit, minmax(300px, 1fr));
          gap: 40px;
        }
        .testimonial {
          padding: 40px;
          background: var(--bg-light);
          border-radius: 12px;
          border: 1px solid var(--border);
        }
        .stars {
          color: #fbbf24;
          margin-bottom: 16px;
          font-size: 14px;
        }
        .testimonial-text {
          font-size: 16px;
          font-style: italic;
          color: var(--text);
          margin-bottom: 20px;
          line-height: 1.8;
        }
        .testimonial-author {
          font-weight: 600;
          color: var(--dark);
        }
        .testimonial-role {
          font-size: 14px;
          color: var(--text-muted);
        }
        .final-cta {
          padding: 100px 20px;
          background: linear-gradient(135deg, var(--dark) 0%, #1a1f3a 100%);
          color: var(--light);
          text-align: center;
        }
        .final-cta h2 {
          font-family: 'Crimson Text', serif;
          font-size: 56px;
          margin-bottom: 24px;
        }
        .final-cta p {
          font-size: 20px;
          margin-bottom: 40px;
          color: rgba(255, 255, 255, 0.9);
        }
        footer {
          background: var(--dark);
          color: rgba(255, 255, 255, 0.7);
          padding: 60px 20px;
          text-align: center;
          font-size: 14px;
        }
        .footer-content {
          max-width: 1200px;
          margin: 0 auto;
          display: grid;
          grid-template-columns: repeat(auto-fit, minmax(200px, 1fr));
          gap: 40px;
          margin-bottom: 40px;
          text-align: left;
        }
        .footer-section h4 {
          color: var(--light);
          margin-bottom: 16px;
          font-size: 14px;
        }
        .footer-section a {
          display: block;
          margin-bottom: 12px;
          color: rgba(255, 255, 255, 0.6);
          text-decoration: none;
          transition: color 0.2s;
        }
        .footer-section a:hover {
          color: var(--light);
        }
        @media (max-width: 768px) {
          .hero h1 { font-size: 42px; }
          .hero-subtitle { font-size: 18px; }
          .section-header h2 { font-size: 36px; }
          .cta-group { flex-direction: column; }
          .btn { width: 100%; }
          .global-content { grid-template-columns: 1fr; }
          .stats { grid-template-columns: 1fr 1fr; }
        }
        :root {
          --bg: #ffffff;
          --bg-secondary: #f8f9fa;
          --bg-tertiary: #f0f2f5;
          --fg: #0f1419;
          --fg-muted: #57606a;
          --fg-light: #8b95a5;
          --border: #d9dfe6;
          --border-light: #e8ecf1;
          --accent: #0969da;
          --accent-hover: #0860ca;
          --accent-light: #f0f8ff;
          --gradient-blue: linear-gradient(135deg, #0969da 0%, #0560ca 100%);
          --space-md: 16px;
          --space-lg: 24px;
          --space-xl: 32px;
          --space-2xl: 48px;
          --space-3xl: 64px;
        }

        @media (prefers-color-scheme: dark) {
          :root {
            --bg: #0d1117;
            --bg-secondary: #161b22;
            --bg-tertiary: #21262d;
            --fg: #f0f6fc;
            --fg-muted: #8b949e;
            --fg-light: #6e7681;
            --border: #30363d;
            --border-light: #21262d;
            --accent: #58a6ff;
            --accent-hover: #79c0ff;
            --accent-light: #0d1424;
            --gradient-blue: linear-gradient(135deg, #58a6ff 0%, #3b8edb 100%);
            color-scheme: dark;
          }
        }

        * {
          margin: 0;
          padding: 0;
          box-sizing: border-box;
        }

        html, body {
          height: 100%;
        }

        body {
          background: var(--bg);
          color: var(--fg);
          font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', 'Roboto', 'Oxygen', 'Ubuntu', 'Cantarell', 'Fira Sans', 'Droid Sans', 'Helvetica Neue', sans-serif;
          font-size: 16px;
          line-height: 1.5;
        }

        h1 {
          font-size: 56px;
          font-weight: 700;
          line-height: 1.15;
          letter-spacing: -1.2px;
          margin-bottom: var(--space-lg);
          text-wrap: balance;
        }

        h2 {
          font-size: 36px;
          font-weight: 700;
          line-height: 1.2;
          letter-spacing: -0.6px;
          margin-bottom: var(--space-lg);
          text-wrap: balance;
        }

        h3 {
          font-size: 24px;
          font-weight: 600;
          line-height: 1.3;
          margin-bottom: var(--space-md);
        }

        p {
          color: var(--fg-muted);
          margin-bottom: var(--space-md);
          line-height: 1.6;
        }

        a {
          color: var(--accent);
          text-decoration: none;
          transition: color 0.2s ease;
        }

        a:hover {
          color: var(--accent-hover);
        }

        .container {
          max-width: 1200px;
          margin: 0 auto;
          padding: 0 16px;
          padding-block: var(--space-lg);
        }

        .hero {
          padding-block: var(--space-3xl);
          background: linear-gradient(180deg, var(--bg) 0%, var(--bg-secondary) 100%);
          border-bottom: 1px solid var(--border-light);
        }

        .hero-content {
          max-width: 700px;
          animation: slideUp 0.6s ease-out;
        }

        @keyframes slideUp {
          from {
            opacity: 0;
            transform: translateY(20px);
          }
          to {
            opacity: 1;
            transform: translateY(0);
          }
        }

        .hero h1 {
          background: linear-gradient(135deg, var(--fg) 0%, var(--fg-muted) 100%);
          -webkit-background-clip: text;
          -webkit-text-fill-color: transparent;
          background-clip: text;
          margin-bottom: var(--space-lg);
        }

        .hero-subtitle {
          font-size: 18px;
          color: var(--fg-muted);
          margin-bottom: var(--space-2xl);
          line-height: 1.65;
          font-weight: 400;
        }

        .hero-ctas {
          display: flex;
          gap: var(--space-md);
          flex-wrap: wrap;
          margin-bottom: var(--space-3xl);
        }

        .btn {
          padding: 14px 32px;
          border-radius: 8px;
          font-weight: 600;
          font-size: 16px;
          cursor: pointer;
          border: none;
          transition: all 0.3s cubic-bezier(0.4, 0, 0.2, 1);
          text-decoration: none;
          display: inline-flex;
          align-items: center;
          justify-content: center;
          gap: var(--space-md);
          position: relative;
          overflow: hidden;
        }

        .btn-primary {
          background: var(--gradient-blue);
          color: white;
          box-shadow: 0 4px 12px rgba(9, 105, 218, 0.25);
        }

        .btn-primary:hover {
          box-shadow: 0 6px 16px rgba(9, 105, 218, 0.35);
          transform: translateY(-2px);
        }

        .btn-primary:active {
          transform: translateY(0);
        }

        .btn-secondary {
          background: var(--bg-secondary);
          color: var(--fg);
          border: 1.5px solid var(--border);
        }

        .btn-secondary:hover {
          background: var(--bg-tertiary);
          border-color: var(--accent);
          color: var(--accent);
        }

        .stats {
          display: grid;
          grid-template-columns: repeat(auto-fit, minmax(220px, 1fr));
          gap: var(--space-xl);
          padding-block: var(--space-2xl) 0;
          border-top: 1px solid var(--border-light);
        }

        .stat {
          padding-block: var(--space-xl);
          position: relative;
        }

        .stat::after {
          content: '';
          position: absolute;
          right: 0;
          top: 50%;
          transform: translateY(-50%);
          width: 1px;
          height: 60%;
          background: var(--border-light);
        }

        .stat:last-child::after {
          display: none;
        }

        .stat-number {
          font-size: 36px;
          font-weight: 700;
          background: linear-gradient(135deg, var(--accent) 0%, var(--accent-hover) 100%);
          -webkit-background-clip: text;
          -webkit-text-fill-color: transparent;
          background-clip: text;
          margin-bottom: var(--space-md);
        }

        .stat-label {
          font-size: 13px;
          color: var(--fg-light);
          text-transform: uppercase;
          letter-spacing: 0.8px;
          font-weight: 600;
        }

        .features-section {
          padding-block: var(--space-3xl);
          border-bottom: 1px solid var(--border-light);
        }

        .section-header {
          max-width: 700px;
          margin-bottom: var(--space-3xl);
        }

        .section-header h2 {
          margin-bottom: var(--space-md);
        }

        .features-grid {
          display: grid;
          grid-template-columns: repeat(auto-fit, minmax(320px, 1fr));
          gap: var(--space-2xl);
        }

        .feature-card {
          padding: var(--space-2xl);
          background: var(--bg-secondary);
          border: 1px solid var(--border-light);
          border-radius: 12px;
          transition: all 0.3s cubic-bezier(0.4, 0, 0.2, 1);
          position: relative;
          overflow: hidden;
        }

        .feature-card::before {
          content: '';
          position: absolute;
          top: 0;
          left: 0;
          right: 0;
          height: 3px;
          background: var(--gradient-blue);
          transform: scaleX(0);
          transform-origin: left;
          transition: transform 0.3s ease;
        }

        .feature-card:hover {
          border-color: var(--accent);
          background: var(--bg-tertiary);
          box-shadow: 0 8px 24px rgba(9, 105, 218, 0.1);
          transform: translateY(-4px);
        }

        .feature-card:hover::before {
          transform: scaleX(1);
        }

        .feature-icon {
          font-size: 32px;
          margin-bottom: var(--space-lg);
          display: inline-block;
        }

        .feature-card h3 {
          margin-bottom: var(--space-md);
          color: var(--fg);
        }

        .feature-card p {
          font-size: 15px;
          margin-bottom: 0;
          line-height: 1.6;
        }

        .capabilities-section {
          padding-block: var(--space-3xl);
          border-bottom: 1px solid var(--border-light);
        }

        .capabilities-grid {
          display: grid;
          grid-template-columns: repeat(auto-fit, minmax(200px, 1fr));
          gap: var(--space-md);
        }

        .capability-tag {
          padding: var(--space-md) var(--space-lg);
          background: var(--bg-secondary);
          border: 1px solid var(--border-light);
          border-radius: 8px;
          font-size: 14px;
          font-weight: 500;
          transition: all 0.2s ease;
          text-align: center;
        }

        .capability-tag:hover {
          border-color: var(--accent);
          background: var(--accent-light);
        }

        .capability-tag.highlight {
          background: var(--gradient-blue);
          color: white;
          border-color: transparent;
          font-weight: 600;
        }

        .capability-tag.highlight:hover {
          box-shadow: 0 4px 12px rgba(9, 105, 218, 0.25);
        }

        .cta-section {
          padding-block: var(--space-3xl);
          text-align: center;
          max-width: 700px;
          margin: 0 auto;
        }

        .cta-section h2 {
          margin-bottom: var(--space-lg);
        }

        .cta-section p {
          margin-bottom: var(--space-2xl);
          font-size: 18px;
          font-weight: 400;
        }

        .verticals-section {
          padding-block: var(--space-3xl);
          border-bottom: 1px solid var(--border-light);
        }

        .verticals-showcase {
          display: grid;
          grid-template-columns: repeat(auto-fit, minmax(140px, 1fr));
          gap: var(--space-md);
        }

        .vertical-item {
          padding: var(--space-lg);
          background: var(--bg-secondary);
          border: 1px solid var(--border-light);
          border-radius: 8px;
          text-align: center;
          font-size: 14px;
          font-weight: 500;
          transition: all 0.2s ease;
        }

        .vertical-item:hover {
          border-color: var(--accent);
          background: var(--accent-light);
          color: var(--accent);
        }

        footer {
          border-top: 1px solid var(--border-light);
          padding-block: var(--space-2xl);
          color: var(--fg-muted);
          font-size: 14px;
          background: var(--bg-secondary);
        }

        .footer-grid {
          display: grid;
          grid-template-columns: repeat(auto-fit, minmax(200px, 1fr));
          gap: var(--space-2xl);
          margin-bottom: var(--space-2xl);
        }

        .footer-section h4 {
          font-weight: 600;
          color: var(--fg);
          margin-bottom: var(--space-md);
          font-size: 14px;
        }

        .footer-section a {
          display: block;
          margin-bottom: var(--space-md);
          color: var(--fg-light);
          font-size: 14px;
          transition: color 0.2s ease;
        }

        .footer-section a:hover {
          color: var(--accent);
        }

        .footer-bottom {
          border-top: 1px solid var(--border-light);
          padding-top: var(--space-lg);
          display: flex;
          justify-content: space-between;
          align-items: center;
          flex-wrap: wrap;
          gap: var(--space-lg);
        }

        @media (max-width: 768px) {
          h1 { font-size: 40px; }
          h2 { font-size: 28px; }
          h3 { font-size: 20px; }
          .hero { padding-block: var(--space-2xl); }
          .container { padding-block: var(--space-lg); }
          .hero-ctas { flex-direction: column; }
          .btn { width: 100%; }
          .features-grid, .capabilities-grid, .verticals-showcase { grid-template-columns: 1fr; }
          .stat::after { display: none; }
          .footer-grid { grid-template-columns: 1fr; }
          .footer-bottom { flex-direction: column; text-align: center; }
        }
      `}</style>

      <section className="hero">
        <div className="container">
          <div className="hero-content">
            <h1>Enterprise ERP for all industries</h1>
            <p className="hero-subtitle">One unified platform. 46+ industry verticals. 214 countries. Built for global scale with enterprise-grade compliance, AI/ML models, and real-time analytics.</p>
            <div className="hero-ctas">
              <Link href="/login" className="btn btn-primary">Start Free Trial</Link>
              <button className="btn btn-secondary" onClick={() => alert('Demo coming soon')}>View Demo</button>
            </div>
          </div>
          <div className="stats">
            <div className="stat">
              <div className="stat-number">46+</div>
              <div className="stat-label">Industry Verticals</div>
            </div>
            <div className="stat">
              <div className="stat-number">214</div>
              <div className="stat-label">Countries Supported</div>
            </div>
            <div className="stat">
              <div className="stat-number">8</div>
              <div className="stat-label">AI/ML Models</div>
            </div>
            <div className="stat">
              <div className="stat-number">50K+</div>
              <div className="stat-label">Concurrent Users</div>
            </div>
          </div>
        </div>
      </section>

      <section className="features-section">
        <div className="container">
          <div className="section-header">
            <h2>Everything you need to operate</h2>
            <p>From CRM to accounting, inventory to billing, compliance to global expansion. Stop managing disconnected tools.</p>
          </div>
          <div className="features-grid">
            <div className="feature-card">
              <div className="feature-icon">📊</div>
              <h3>CRM & Engagement</h3>
              <p>Multi-channel campaigns, customer journeys, real-time attribution, and engagement automation across email, SMS, WhatsApp, and push.</p>
            </div>
            <div className="feature-card">
              <div className="feature-icon">📦</div>
              <h3>Inventory & Procurement</h3>
              <p>Real-time stock tracking, automated reordering, supplier management, and fulfillment optimization with FedEx, UPS, and DHL integration.</p>
            </div>
            <div className="feature-card">
              <div className="feature-icon">💰</div>
              <h3>Accounting & Finance</h3>
              <p>Multi-currency accounting, automated reconciliation, tax compliance across 214 countries, and real-time financial reporting.</p>
            </div>
            <div className="feature-card">
              <div className="feature-icon">🛒</div>
              <h3>Billing & Subscriptions</h3>
              <p>Flexible pricing models, usage-based billing, automated invoicing, revenue analytics, and Stripe/PayPal integration.</p>
            </div>
            <div className="feature-card">
              <div className="feature-icon">🚀</div>
              <h3>Growth & Analytics</h3>
              <p>Lead scoring, opportunity management, revenue forecasting, customer segmentation, and AI-powered growth recommendations.</p>
            </div>
            <div className="feature-card">
              <div className="feature-icon">🔒</div>
              <h3>Security & Compliance</h3>
              <p>SOC2, HIPAA, GDPR, PCI-DSS ready. Row-level security, audit trails, encryption at rest, and automated compliance reporting.</p>
            </div>
          </div>
        </div>
      </section>

      <section className="capabilities-section">
        <div className="container">
          <div className="section-header">
            <h2>AI-powered insights</h2>
            <p>Eight machine learning models deliver 10x ROI in the first month. Demand forecasting, churn prediction, fraud detection, and more.</p>
          </div>
          <div className="capabilities-grid">
            <div className="capability-tag highlight">Demand Forecasting</div>
            <div className="capability-tag">Churn Prediction</div>
            <div className="capability-tag highlight">Fraud Detection</div>
            <div className="capability-tag">Upsell Recommendations</div>
            <div className="capability-tag highlight">Price Optimization</div>
            <div className="capability-tag">Customer Segmentation</div>
            <div className="capability-tag highlight">Inventory Optimization</div>
            <div className="capability-tag">Lead Scoring</div>
          </div>
        </div>
      </section>

      <section className="verticals-section">
        <div className="container">
          <div className="section-header">
            <h2>Purpose-built for every industry</h2>
            <p>From retail and e-commerce to manufacturing, healthcare, hospitality, professional services, and beyond. 46+ industry templates with pre-configured workflows.</p>
          </div>
          <div className="verticals-showcase">
            <div className="vertical-item">Retail</div>
            <div className="vertical-item">E-Commerce</div>
            <div className="vertical-item">Manufacturing</div>
            <div className="vertical-item">Healthcare</div>
            <div className="vertical-item">Hospitality</div>
            <div className="vertical-item">SaaS</div>
            <div className="vertical-item">Professional Services</div>
            <div className="vertical-item">Financial Services</div>
            <div className="vertical-item">Logistics</div>
            <div className="vertical-item">Education</div>
            <div className="vertical-item">Non-Profit</div>
            <div className="vertical-item">+ 35 More</div>
          </div>
        </div>
      </section>

      <section className="features-section">
        <div className="container">
          <div className="section-header">
            <h2>Built for global operations</h2>
            <p>Deploy worldwide with automatic tax compliance, multi-currency support, and localized workflows for 214 countries.</p>
          </div>
          <div className="features-grid">
            <div className="feature-card">
              <div className="feature-icon">🌍</div>
              <h3>214 Countries</h3>
              <p>Tax rules, compliance requirements, and regulatory frameworks automatically configured for your markets.</p>
            </div>
            <div className="feature-card">
              <div className="feature-icon">💱</div>
              <h3>50+ Currencies</h3>
              <p>Real-time exchange rates, automatic currency conversion, and multi-currency billing.</p>
            </div>
            <div className="feature-card">
              <div className="feature-icon">🗣️</div>
              <h3>50+ Languages</h3>
              <p>Localized interfaces, translated documents, and language-specific formatting.</p>
            </div>
          </div>
        </div>
      </section>

      <section className="capabilities-section">
        <div className="container">
          <div className="section-header">
            <h2>Connect everything</h2>
            <p>Native integrations with Shopify, HubSpot, Salesforce, Xero, QuickBooks, and 40+ other platforms.</p>
          </div>
          <div className="capabilities-grid">
            <div className="capability-tag">Shopify</div>
            <div className="capability-tag">HubSpot</div>
            <div className="capability-tag">Salesforce</div>
            <div className="capability-tag">Xero</div>
            <div className="capability-tag">QuickBooks</div>
            <div className="capability-tag">Stripe</div>
            <div className="capability-tag">PayPal</div>
            <div className="capability-tag">FedEx</div>
            <div className="capability-tag">UPS</div>
            <div className="capability-tag">Slack</div>
            <div className="capability-tag">+ 30 More</div>
          </div>
        </div>
      </section>

      <section className="features-section">
        <div className="container">
          <div className="section-header">
            <h2>Scale without limits</h2>
            <p>Tested to 50,000+ concurrent users. Multi-tenant architecture. Global CDN. Sub-100ms latency. 99.9%+ uptime SLA.</p>
          </div>
          <div className="features-grid">
            <div className="feature-card">
              <div className="feature-icon">⚡</div>
              <h3>&lt;100ms Latency</h3>
              <p>Lightning-fast response times regardless of location. Global CDN ensures users everywhere experience the same speed.</p>
            </div>
            <div className="feature-card">
              <div className="feature-icon">🔄</div>
              <h3>99.9% Uptime</h3>
              <p>Enterprise-grade reliability with automatic failover, redundancy, and disaster recovery.</p>
            </div>
            <div className="feature-card">
              <div className="feature-icon">📈</div>
              <h3>Unlimited Scale</h3>
              <p>From 100 to 100 million records. Automatic sharding, caching, and optimization as you grow.</p>
            </div>
          </div>
        </div>
      </section>

      <section className="cta-section">
        <div className="container">
          <h2>Ready to transform your operations?</h2>
          <p>Join enterprises worldwide who've unified their operations on Get-ly. Get started in minutes.</p>
          <div className="hero-ctas" style={{ justifyContent: 'center' }}>
            <Link href="/login" className="btn btn-primary">Start Your Free Trial</Link>
            <button className="btn btn-secondary" onClick={() => alert('Demo coming soon')}>Schedule Demo</button>
          </div>
        </div>
      </section>

      <footer>
        <div className="container">
          <div className="footer-grid">
            <div className="footer-section">
              <h4>Product</h4>
              <Link href="#pricing">Pricing</Link>
              <Link href="#security">Security</Link>
              <Link href="#compliance">Compliance</Link>
              <Link href="#roadmap">Roadmap</Link>
            </div>
            <div className="footer-section">
              <h4>Company</h4>
              <Link href="#about">About</Link>
              <Link href="#blog">Blog</Link>
              <Link href="#careers">Careers</Link>
              <Link href="#press">Press</Link>
            </div>
            <div className="footer-section">
              <h4>Resources</h4>
              <Link href="#docs">Documentation</Link>
              <Link href="#api">API Reference</Link>
              <Link href="#support">Support</Link>
              <Link href="#community">Community</Link>
            </div>
            <div className="footer-section">
              <h4>Legal</h4>
              <Link href="#privacy">Privacy</Link>
              <Link href="#terms">Terms</Link>
              <Link href="#cookies">Cookies</Link>
              <Link href="#dpa">DPA</Link>
            </div>
          </div>
          <div className="footer-bottom">
            <p>&copy; 2026 Get-ly. All rights reserved.</p>
            <div style={{ display: 'flex', gap: '24px' }}>
              <Link href="#twitter">Twitter</Link>
              <Link href="#linkedin">LinkedIn</Link>
              <Link href="#github">GitHub</Link>
            </div>
          </div>
        </div>
      </footer>
    </>
  );
}
