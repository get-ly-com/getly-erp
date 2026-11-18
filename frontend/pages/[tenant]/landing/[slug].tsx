import React, { useEffect, useState } from 'react';
import { useRouter } from 'next/router';
import Head from 'next/head';
import { PixelTracker } from '@/lib/pixel-tracking';

export default function PublicLandingPage() {
  const router = useRouter();
  const { tenant, slug } = router.query;

  const [landing_page, setLandingPage] = useState<any>(null);
  const [form_data, setFormData] = useState<any>(null);
  const [isLoading, setIsLoading] = useState(true);
  const [error, setError] = useState('');
  const [tracker, setTracker] = useState<PixelTracker | null>(null);
  const [formSubmitted, setFormSubmitted] = useState(false);

  useEffect(() => {
    if (!slug) return;

    async function fetchLandingPage() {
      try {
        // Fetch landing page by slug
        const response = await fetch(`/api/engagement/landing-pages?slug=${slug}`);
        if (!response.ok) throw new Error('Not found');

        const data = await response.json();
        if (!data.id) throw new Error('Page not found');

        setLandingPage(data);

        // Initialize pixel tracking
        const pixelTracker = new PixelTracker(data.id);
        setTracker(pixelTracker);
        pixelTracker.initialize();
      } catch (err) {
        setError(err instanceof Error ? err.message : 'Failed to load');
      } finally {
        setIsLoading(false);
      }
    }

    fetchLandingPage();
  }, [slug]);

  const handleFormSubmit = async (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    if (!landing_page) return;

    const formElement = e.currentTarget;
    const data = new FormData(formElement);
    const form_values: Record<string, any> = {};

    Array.from(data.entries()).forEach(([key, value]) => {
      form_values[key] = value;
    });

    try {
      // Track form submission
      if (tracker) {
        tracker.trackFormSubmit(landing_page.form_id || 'unknown');
      }

      // Submit form
      const response = await fetch('/api/engagement/form-submissions', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          form_id: landing_page.form_id,
          landing_page_id: landing_page.id,
          data: form_values,
          email: form_values.email,
          phone: form_values.phone,
        }),
      });

      if (!response.ok) throw new Error('Submission failed');

      setFormData(form_values);
      setFormSubmitted(true);

      // Show thank you message
      setTimeout(() => {
        if (landing_page.thank_you_redirect_url) {
          window.location.href = landing_page.thank_you_redirect_url;
        }
      }, 2000);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Submission failed');
    }
  };

  if (isLoading) {
    return (
      <div className="loading-page">
        <div className="spinner"></div>
      </div>
    );
  }

  if (error || !landing_page) {
    return (
      <div className="error-page">
        <h1>Page Not Found</h1>
        <p>{error || 'This landing page no longer exists.'}</p>
      </div>
    );
  }

  if (formSubmitted) {
    return (
      <div className="thank-you-page">
        <div className="thank-you-content">
          <h1>✓ Thank You!</h1>
          <p>{landing_page.thank_you_message}</p>
          <p className="redirect-message">Redirecting...</p>
        </div>
      </div>
    );
  }

  return (
    <>
      <Head>
        <title>{landing_page.title || landing_page.name} • Get-ly</title>
        <meta name="description" content={landing_page.description || ''} />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
      </Head>

      <main className="landing-page">
        {/* Hero Section */}
        <section className="hero-section">
          <div className="hero-content">
            <h1>{landing_page.title}</h1>
            {landing_page.description && (
              <p className="subtitle">{landing_page.description}</p>
            )}
          </div>
        </section>

        {/* Form Section */}
        {landing_page.form_id && (
          <section className="form-section">
            <div className="form-container">
              <h2>Get Started</h2>
              <form onSubmit={handleFormSubmit} className="lead-form">
                <div className="form-group">
                  <label htmlFor="email">Email</label>
                  <input
                    id="email"
                    type="email"
                    name="email"
                    placeholder="your@email.com"
                    required
                  />
                </div>

                <div className="form-group">
                  <label htmlFor="phone">Phone</label>
                  <input
                    id="phone"
                    type="tel"
                    name="phone"
                    placeholder="+1 (555) 123-4567"
                  />
                </div>

                <div className="form-group">
                  <label htmlFor="name">Name</label>
                  <input
                    id="name"
                    type="text"
                    name="name"
                    placeholder="Your name"
                    required
                  />
                </div>

                <div className="form-group">
                  <label htmlFor="message">Message</label>
                  <textarea
                    id="message"
                    name="message"
                    placeholder="Tell us more..."
                    rows={4}
                  />
                </div>

                <button type="submit" className="submit-btn">
                  Submit →
                </button>
              </form>
            </div>
          </section>
        )}

        {/* Tracking Pixel */}
        <img
          src={`/api/engagement/tracking/pixel?lpid=${landing_page.id}&type=pageview`}
          alt=""
          style={{ display: 'none' }}
        />
      </main>

      <style jsx>{`
        .landing-page {
          min-height: 100vh;
          background: white;
        }

        .hero-section {
          padding: 4rem 2rem;
          text-align: center;
          background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
          color: white;
        }

        .hero-content {
          max-width: 600px;
          margin: 0 auto;
        }

        .hero-section h1 {
          font-size: 3rem;
          margin: 0 0 1rem 0;
          font-weight: 700;
        }

        .subtitle {
          font-size: 1.25rem;
          margin: 0;
          opacity: 0.95;
        }

        .form-section {
          padding: 4rem 2rem;
          background: #f9f9f9;
        }

        .form-container {
          max-width: 500px;
          margin: 0 auto;
          background: white;
          padding: 2rem;
          border-radius: 8px;
          box-shadow: 0 2px 12px rgba(0, 0, 0, 0.1);
        }

        .form-container h2 {
          margin-top: 0;
          font-size: 1.75rem;
          text-align: center;
        }

        .lead-form {
          display: flex;
          flex-direction: column;
          gap: 1.5rem;
        }

        .form-group {
          display: flex;
          flex-direction: column;
        }

        .form-group label {
          font-weight: 600;
          margin-bottom: 0.5rem;
          color: #333;
        }

        .form-group input,
        .form-group textarea {
          padding: 0.75rem;
          border: 1px solid #ddd;
          border-radius: 4px;
          font-size: 1rem;
          font-family: inherit;
        }

        .form-group input:focus,
        .form-group textarea:focus {
          outline: none;
          border-color: #667eea;
          box-shadow: 0 0 0 3px rgba(102, 126, 234, 0.1);
        }

        .submit-btn {
          padding: 1rem;
          background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
          color: white;
          border: none;
          border-radius: 4px;
          font-size: 1rem;
          font-weight: 600;
          cursor: pointer;
          transition: transform 0.2s;
        }

        .submit-btn:hover {
          transform: translateY(-2px);
        }

        .thank-you-page {
          min-height: 100vh;
          display: flex;
          align-items: center;
          justify-content: center;
          background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
        }

        .thank-you-content {
          text-align: center;
          color: white;
          animation: slideIn 0.5s ease-out;
        }

        .thank-you-content h1 {
          font-size: 3rem;
          margin: 0 0 1rem 0;
        }

        .thank-you-content p {
          font-size: 1.1rem;
          margin: 0.5rem 0;
        }

        .redirect-message {
          font-size: 0.9rem;
          opacity: 0.8;
        }

        .loading-page {
          min-height: 100vh;
          display: flex;
          align-items: center;
          justify-content: center;
          background: #f9f9f9;
        }

        .spinner {
          width: 50px;
          height: 50px;
          border: 4px solid #f3f3f3;
          border-top: 4px solid #667eea;
          border-radius: 50%;
          animation: spin 1s linear infinite;
        }

        .error-page {
          min-height: 100vh;
          display: flex;
          flex-direction: column;
          align-items: center;
          justify-content: center;
          padding: 2rem;
          text-align: center;
        }

        .error-page h1 {
          font-size: 2.5rem;
          margin: 0 0 1rem 0;
        }

        .error-page p {
          font-size: 1.1rem;
          color: #666;
        }

        @keyframes slideIn {
          from {
            opacity: 0;
            transform: translateY(20px);
          }
          to {
            opacity: 1;
            transform: translateY(0);
          }
        }

        @keyframes spin {
          0% {
            transform: rotate(0deg);
          }
          100% {
            transform: rotate(360deg);
          }
        }

        @media (max-width: 768px) {
          .hero-section h1 {
            font-size: 2rem;
          }

          .subtitle {
            font-size: 1rem;
          }

          .form-container {
            padding: 1.5rem;
          }
        }
      `}</style>
    </>
  );
}
