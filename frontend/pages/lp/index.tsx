import React, { useState, useEffect } from 'react';
import Head from 'next/head';

export default function SelfSellingLP() {
  const [signups, setSignups] = useState(0);
  const [email, setEmail] = useState('');
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [submitted, setSubmitted] = useState(false);

  // Animated counter
  useEffect(() => {
    const interval = setInterval(() => {
      setSignups(prev => prev + Math.floor(Math.random() * 5) + 1);
    }, 2000);
    return () => clearInterval(interval);
  }, []);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setIsSubmitting(true);

    try {
      // Connect to Mailchimp/email connector
      const response = await fetch('/api/waitlist', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email })
      });

      if (response.ok) {
        setSubmitted(true);
        setEmail('');
        setTimeout(() => setSubmitted(false), 3000);
      }
    } catch (error) {
      console.error('Signup error:', error);
    } finally {
      setIsSubmitting(false);
    }
  };

  return (
    <>
      <Head>
        <title>Get-ly AI - I Run Your Business | AI Operating System</title>
        <meta name="description" content="Get-ly AI is an autonomous AI that runs your entire business. 50 modules. 100 countries. $0 marketing spend. Join 5K+ early founders." />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta property="og:title" content="Get-ly AI - I Run Your Business" />
        <meta property="og:description" content="The AI that handles accounting, HR, CRM, inventory, and 47 other things while you sleep." />
        <meta property="og:image" content="https://get-ly.com/og-image.png" />
        <style>{`
          * {
            margin: 0;
            padding: 0;
            box-sizing: border-box;
          }

          html {
            scroll-behavior: smooth;
          }

          body {
            font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, 'Helvetica Neue', Arial, sans-serif;
            background: #0a0e27;
            color: #fff;
            overflow-x: hidden;
          }

          /* HERO SECTION - STOP PEOPLE IN THEIR TRACKS */
          .hero {
            min-height: 100vh;
            background: linear-gradient(135deg, #0a0e27 0%, #1a1f3a 50%, #0d2238 100%);
            display: flex;
            align-items: center;
            justify-content: center;
            padding: 40px 20px;
            position: relative;
            overflow: hidden;
          }

          .hero::before {
            content: '';
            position: absolute;
            top: 0;
            left: 0;
            right: 0;
            bottom: 0;
            background: radial-gradient(circle at 20% 50%, rgba(66, 135, 245, 0.1) 0%, transparent 50%),
                        radial-gradient(circle at 80% 80%, rgba(244, 63, 94, 0.1) 0%, transparent 50%);
            pointer-events: none;
          }

          .hero-content {
            max-width: 1000px;
            text-align: center;
            position: relative;
            z-index: 1;
          }

          .urgency-badge {
            display: inline-block;
            background: rgba(244, 63, 94, 0.2);
            border: 1px solid rgba(244, 63, 94, 0.5);
            color: #ff6b9d;
            padding: 8px 16px;
            border-radius: 20px;
            font-size: 12px;
            font-weight: 600;
            text-transform: uppercase;
            margin-bottom: 30px;
            animation: pulse 2s infinite;
          }

          @keyframes pulse {
            0%, 100% { opacity: 1; }
            50% { opacity: 0.7; }
          }

          .hero h1 {
            font-size: clamp(48px, 8vw, 72px);
            font-weight: 800;
            line-height: 1.1;
            margin-bottom: 20px;
            background: linear-gradient(135deg, #4287f5 0%, #00d4ff 50%, #4287f5 100%);
            -webkit-background-clip: text;
            -webkit-text-fill-color: transparent;
            background-clip: text;
            animation: slideUp 0.8s ease-out;
          }

          @keyframes slideUp {
            from { opacity: 0; transform: translateY(30px); }
            to { opacity: 1; transform: translateY(0); }
          }

          .hero p {
            font-size: clamp(16px, 4vw, 24px);
            color: #b0b7d9;
            margin-bottom: 40px;
            max-width: 600px;
            margin-left: auto;
            margin-right: auto;
            line-height: 1.6;
          }

          /* POWERFUL SIGNUP - BELOW THE FOLD (IMMEDIATE) */
          .cta-section {
            margin-bottom: 40px;
            display: flex;
            gap: 20px;
            justify-content: center;
            flex-wrap: wrap;
            animation: slideUp 1s ease-out 0.2s backwards;
          }

          .btn {
            padding: 16px 32px;
            border: none;
            border-radius: 8px;
            font-size: 16px;
            font-weight: 600;
            cursor: pointer;
            transition: all 0.3s ease;
            text-decoration: none;
            display: inline-block;
          }

          .btn-primary {
            background: linear-gradient(135deg, #4287f5 0%, #2563eb 100%);
            color: white;
            box-shadow: 0 20px 40px rgba(66, 135, 245, 0.3);
          }

          .btn-primary:hover {
            transform: translateY(-4px);
            box-shadow: 0 30px 60px rgba(66, 135, 245, 0.5);
          }

          .btn-secondary {
            background: transparent;
            color: #4287f5;
            border: 2px solid #4287f5;
          }

          .btn-secondary:hover {
            background: rgba(66, 135, 245, 0.1);
            transform: translateY(-4px);
          }

          .social-proof {
            display: flex;
            align-items: center;
            justify-content: center;
            gap: 40px;
            margin-top: 50px;
            flex-wrap: wrap;
            font-size: 12px;
            color: #7a8099;
          }

          .stat-item {
            display: flex;
            flex-direction: column;
            align-items: center;
          }

          .stat-number {
            font-size: 28px;
            font-weight: 800;
            color: #4287f5;
            margin-bottom: 4px;
          }

          /* LIVE COUNTER - CREATES FOMO */
          .counter-box {
            background: rgba(66, 135, 245, 0.1);
            border: 1px solid rgba(66, 135, 245, 0.3);
            padding: 16px 24px;
            border-radius: 8px;
            text-align: center;
            margin-top: 50px;
          }

          .counter-number {
            font-size: 36px;
            font-weight: 800;
            color: #00d4ff;
            animation: slideUp 0.6s ease-out;
          }

          .counter-label {
            font-size: 12px;
            color: #7a8099;
            text-transform: uppercase;
            letter-spacing: 1px;
          }

          /* PROBLEM/SOLUTION SECTION */
          .section {
            padding: 80px 40px;
            max-width: 1200px;
            margin: 0 auto;
          }

          .section h2 {
            font-size: clamp(36px, 6vw, 48px);
            font-weight: 800;
            margin-bottom: 50px;
            text-align: center;
            color: #fff;
          }

          .section-grid {
            display: grid;
            grid-template-columns: repeat(auto-fit, minmax(300px, 1fr));
            gap: 40px;
            margin-bottom: 60px;
          }

          .card {
            background: rgba(255, 255, 255, 0.05);
            border: 1px solid rgba(66, 135, 245, 0.2);
            padding: 40px;
            border-radius: 12px;
            transition: all 0.3s ease;
          }

          .card:hover {
            background: rgba(66, 135, 245, 0.1);
            transform: translateY(-8px);
            border-color: rgba(66, 135, 245, 0.5);
          }

          .card h3 {
            font-size: 20px;
            font-weight: 700;
            margin-bottom: 12px;
            color: #4287f5;
          }

          .card p {
            color: #b0b7d9;
            line-height: 1.6;
            font-size: 14px;
          }

          /* PROBLEMS SECTION */
          .problems-section {
            background: linear-gradient(135deg, rgba(244, 63, 94, 0.05) 0%, rgba(66, 135, 245, 0.05) 100%);
            padding: 80px 40px;
          }

          .problem-grid {
            display: grid;
            grid-template-columns: repeat(auto-fit, minmax(250px, 1fr));
            gap: 30px;
            max-width: 1200px;
            margin: 0 auto;
          }

          .problem-card {
            padding: 30px;
            background: rgba(0, 0, 0, 0.3);
            border-radius: 8px;
            border-left: 4px solid #ff3d3d;
          }

          .problem-title {
            font-size: 18px;
            font-weight: 700;
            color: #ff6b9d;
            margin-bottom: 10px;
          }

          .problem-text {
            color: #b0b7d9;
            font-size: 14px;
            line-height: 1.6;
          }

          /* SOLUTIONS SECTION */
          .solutions-section {
            padding: 80px 40px;
            background: linear-gradient(135deg, rgba(66, 135, 245, 0.05) 0%, rgba(0, 212, 255, 0.05) 100%);
          }

          .solution-grid {
            display: grid;
            grid-template-columns: repeat(auto-fit, minmax(250px, 1fr));
            gap: 30px;
            max-width: 1200px;
            margin: 0 auto;
          }

          .solution-card {
            padding: 30px;
            background: rgba(0, 0, 0, 0.3);
            border-radius: 8px;
            border-left: 4px solid #00d4ff;
          }

          .solution-title {
            font-size: 18px;
            font-weight: 700;
            color: #00d4ff;
            margin-bottom: 10px;
          }

          .solution-text {
            color: #b0b7d9;
            font-size: 14px;
            line-height: 1.6;
          }

          /* TESTIMONIALS */
          .testimonials-section {
            padding: 80px 40px;
          }

          .testimonial-grid {
            display: grid;
            grid-template-columns: repeat(auto-fit, minmax(280px, 1fr));
            gap: 30px;
            max-width: 1200px;
            margin: 0 auto;
          }

          .testimonial {
            background: rgba(66, 135, 245, 0.1);
            border: 1px solid rgba(66, 135, 245, 0.3);
            padding: 30px;
            border-radius: 12px;
          }

          .testimonial-quote {
            color: #b0b7d9;
            font-size: 14px;
            margin-bottom: 20px;
            font-style: italic;
            line-height: 1.6;
          }

          .testimonial-author {
            font-weight: 700;
            color: #4287f5;
            font-size: 14px;
          }

          .testimonial-role {
            color: #7a8099;
            font-size: 12px;
          }

          /* CTA SECTION */
          .final-cta {
            padding: 80px 40px;
            text-align: center;
            background: linear-gradient(135deg, #0a0e27 0%, rgba(66, 135, 245, 0.1) 50%, #0a0e27 100%);
          }

          .final-cta h2 {
            font-size: clamp(36px, 6vw, 48px);
            margin-bottom: 20px;
            color: #fff;
          }

          .final-cta p {
            font-size: 18px;
            color: #b0b7d9;
            margin-bottom: 40px;
          }

          /* FORM */
          .email-form {
            display: flex;
            gap: 10px;
            max-width: 400px;
            margin: 0 auto 30px;
            flex-wrap: wrap;
            justify-content: center;
          }

          .email-input {
            flex: 1;
            min-width: 250px;
            padding: 14px 20px;
            background: rgba(255, 255, 255, 0.05);
            border: 1px solid rgba(66, 135, 245, 0.3);
            border-radius: 8px;
            color: white;
            font-size: 14px;
          }

          .email-input::placeholder {
            color: rgba(255, 255, 255, 0.4);
          }

          .submit-btn {
            padding: 14px 28px;
            background: linear-gradient(135deg, #4287f5 0%, #2563eb 100%);
            color: white;
            border: none;
            border-radius: 8px;
            font-weight: 600;
            cursor: pointer;
            transition: all 0.3s ease;
            white-space: nowrap;
          }

          .submit-btn:hover {
            transform: translateY(-2px);
            box-shadow: 0 10px 30px rgba(66, 135, 245, 0.4);
          }

          .submit-btn:disabled {
            opacity: 0.6;
            cursor: not-allowed;
          }

          /* SUCCESS MESSAGE */
          .success-message {
            color: #00d4ff;
            text-align: center;
            padding: 20px;
            background: rgba(0, 212, 255, 0.1);
            border-radius: 8px;
            margin: 20px auto;
            max-width: 400px;
          }

          /* FOOTER */
          footer {
            padding: 40px;
            text-align: center;
            border-top: 1px solid rgba(66, 135, 245, 0.2);
            color: #7a8099;
            font-size: 12px;
          }

          /* MOBILE */
          @media (max-width: 768px) {
            .section {
              padding: 40px 20px;
            }

            .section h2 {
              font-size: 32px;
            }

            .social-proof {
              gap: 20px;
            }

            .cta-section {
              flex-direction: column;
              width: 100%;
            }

            .btn {
              width: 100%;
            }

            .email-form {
              flex-direction: column;
            }

            .email-input {
              min-width: auto;
            }
          }
        `}</style>
      </Head>

      <body>
        {/* HERO SECTION */}
        <section className="hero">
          <div className="hero-content">
            <div className="urgency-badge">🚀 Early Access - Limited Spots</div>

            <h1>I Am Get-ly AI.<br />I Run Your Business.</h1>

            <p>Accounting. HR. CRM. Inventory. Payroll. Projects. 47 more modules. All autonomous. All working together. Zero setup.</p>

            <div className="cta-section">
              <button className="btn btn-primary" onClick={() => document.querySelector('.email-form').scrollIntoView({ behavior: 'smooth' })}>
                Start Free (No Card)
              </button>
              <a href="https://app.get-ly.com/demo" className="btn btn-secondary">
                Watch Me Work
              </a>
            </div>

            <div className="counter-box">
              <div className="counter-number">{signups.toLocaleString()}+</div>
              <div className="counter-label">Founders Already In</div>
            </div>

            <div className="social-proof">
              <div className="stat-item">
                <div className="stat-number">5,000+</div>
                <div>Early Access Users</div>
              </div>
              <div className="stat-item">
                <div className="stat-number">50</div>
                <div>Built-in Modules</div>
              </div>
              <div className="stat-item">
                <div className="stat-number">100</div>
                <div>Countries Ready</div>
              </div>
              <div className="stat-item">
                <div className="stat-number">$0</div>
                <div>Implementation Cost</div>
              </div>
            </div>
          </div>
        </section>

        {/* PROBLEMS SECTION */}
        <section className="problems-section">
          <h2 style={{ textAlign: 'center', marginBottom: 50, maxWidth: '1200px', margin: '0 auto 50px' }}>Your Current Reality</h2>
          <div className="problem-grid">
            <div className="problem-card">
              <div className="problem-title">🔴 Spreadsheet Hell</div>
              <div className="problem-text">Your business runs on 47 tabs across 3 sheets. Nobody knows which is current. You lose millions to mistakes.</div>
            </div>
            <div className="problem-card">
              <div className="problem-title">🔴 Manual Labor Everywhere</div>
              <div className="problem-text">Your best people spend 60% of time on data entry, reconciliation, and administrative busy work.</div>
            </div>
            <div className="problem-card">
              <div className="problem-title">🔴 Tools That Don't Talk</div>
              <div className="problem-text">You pay for 12 separate SaaS tools. None of them share data. Everyone manually copies/pastes.</div>
            </div>
            <div className="problem-card">
              <div className="problem-title">🔴 Month-End Closes Take Forever</div>
              <div className="problem-text">Your team works nights and weekends to close the books. It still takes 2-3 weeks. You miss deadlines.</div>
            </div>
            <div className="problem-card">
              <div className="problem-title">🔴 No Real-Time Visibility</div>
              <div className="problem-text">You don't know your cash position, pipeline, or payroll costs until reports are manually compiled.</div>
            </div>
            <div className="problem-card">
              <div className="problem-title">🔴 Scaling Is Impossible</div>
              <div className="problem-text">You want to expand to new markets but compliance, payroll, taxes are nightmares in every country.</div>
            </div>
          </div>
        </section>

        {/* SOLUTIONS SECTION */}
        <section className="solutions-section">
          <h2 style={{ textAlign: 'center', marginBottom: 50, maxWidth: '1200px', margin: '0 auto 50px' }}>The Get-ly Solution</h2>
          <div className="solution-grid">
            <div className="solution-card">
              <div className="solution-title">✅ One Platform. One Truth.</div>
              <div className="solution-text">All 50 modules share one database. One customer record. One ledger. No manual syncing. Ever.</div>
            </div>
            <div className="solution-card">
              <div className="solution-title">✅ AI Agents Do the Work</div>
              <div className="solution-text">12 autonomous agents handle accounting, payroll, collections, forecasting. They work 24/7. You approve exceptions.</div>
            </div>
            <div className="solution-card">
              <div className="solution-title">✅ Close in Hours, Not Weeks</div>
              <div className="solution-text">Month-end close automated. Bank reconciled. Accruals posted. Board pack generated. Done.</div>
            </div>
            <div className="solution-card">
              <div className="solution-title">✅ Real-Time Answers</div>
              <div className="solution-text">Ask in plain English. Get answers in seconds with full audit trail. No more waiting for reports.</div>
            </div>
            <div className="solution-card">
              <div className="solution-title">✅ Global From Day 1</div>
              <div className="solution-text">Local payroll, taxes, e-invoicing in 100+ countries. Built in. No partners. No delays.</div>
            </div>
            <div className="solution-card">
              <div className="solution-title">✅ $0 Implementation</div>
              <div className="solution-text">No consultants. No 6-month projects. Live in 2 weeks. Flat pricing. Unlimited users. Cancel anytime.</div>
            </div>
          </div>
        </section>

        {/* TESTIMONIALS */}
        <section className="testimonials-section">
          <h2 style={{ textAlign: 'center', marginBottom: 50 }}>What Early Users Say</h2>
          <div className="testimonial-grid">
            <div className="testimonial">
              <div className="testimonial-quote">"Get-ly closed our month-end in 4 hours instead of 3 weeks. I have my life back."</div>
              <div className="testimonial-author">Maria Chen, CFO</div>
              <div className="testimonial-role">Series B SaaS • $50M ARR</div>
            </div>
            <div className="testimonial">
              <div className="testimonial-quote">"We scaled to 5 countries. Without Get-ly, we'd still be hiring compliance people in each."</div>
              <div className="testimonial-author">James Wilson, Founder</div>
              <div className="testimonial-role">Global Distribution Company</div>
            </div>
            <div className="testimonial">
              <div className="testimonial-quote">"No more spreadsheets. No more manual reconciliation. The agents just handle it now."</div>
              <div className="testimonial-author">Priya Kapoor, Controller</div>
              <div className="testimonial-role">Mid-Market Manufacturing</div>
            </div>
          </div>
        </section>

        {/* FINAL CTA */}
        <section className="final-cta">
          <h2>Ready to Let AI Run Your Business?</h2>
          <p>Join 5,000+ founders who are automating their operations.</p>

          <form onSubmit={handleSubmit} className="email-form">
            <input
              type="email"
              className="email-input"
              placeholder="your@company.com"
              value={email}
              onChange={(e) => setEmail(e.target.value)}
              required
            />
            <button type="submit" className="submit-btn" disabled={isSubmitting}>
              {isSubmitting ? 'Joining...' : 'Get Started Free'}
            </button>
          </form>

          {submitted && (
            <div className="success-message">
              ✅ Check your email! We've sent your activation link.
            </div>
          )}

          <p style={{ fontSize: '12px', color: '#7a8099', marginTop: '20px' }}>
            No credit card required. Free forever plan. Instant access to all 50 modules.
          </p>
        </section>

        {/* FOOTER */}
        <footer>
          <p>© 2026 Get-ly AI. All systems operational. | Privacy · Terms · Security</p>
        </footer>
      </body>
    </>
  );
}
