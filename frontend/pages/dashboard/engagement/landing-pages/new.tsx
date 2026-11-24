import React, { useState } from 'react';
import Head from 'next/head';
import Link from 'next/link';
import EngagementNav from '@/components/EngagementNav';

export default function NewLandingPage() {
  const [name, setName] = useState('');
  const [slug, setSlug] = useState('');
  const [description, setDescription] = useState('');
  const [layoutType, setLayoutType] = useState('hero-form');
  const [isLoading, setIsLoading] = useState(false);
  const [error, setError] = useState('');

  const generateSlug = (value: string) => {
    return value
      .toLowerCase()
      .replace(/\s+/g, '-')
      .replace(/[^a-z0-9-]/g, '')
      .replace(/-+/g, '-')
      .replace(/^-|-$/g, '');
  };

  const handleNameChange = (e: React.ChangeEvent<HTMLInputElement>) => {
    const value = e.target.value;
    setName(value);
    setSlug(generateSlug(value));
  };

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    setIsLoading(true);

    try {
      const response = await fetch('/api/engagement/landing-pages', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          name,
          slug,
          description,
          layout_type: layoutType,
        }),
      });

      if (!response.ok) {
        const data = await response.json();
        throw new Error(data.error || 'Failed to create landing page');
      }

      const data = await response.json();
      // Redirect to editor
      window.location.href = `/dashboard/engagement/landing-pages/${data.id}`;
    } catch (err) {
      setError(err instanceof Error ? err.message : 'An error occurred');
    } finally {
      setIsLoading(false);
    }
  };

  return (
    <>
      <Head>
        <title>Create Landing Page • Engagement • Get-ly</title>
      </Head>
      <EngagementNav />

      <div className="page">
        <div className="page-header">
          <Link href="/dashboard/engagement/landing-pages" className="back-link">
            ← Landing Pages
          </Link>
          <h1>Create Landing Page</h1>
        </div>

        <div className="form-container">
          <form onSubmit={handleSubmit} className="form">
            {error && <div className="error-box">{error}</div>}

            <div className="form-group">
              <label htmlFor="name">Page Name</label>
              <input
                id="name"
                type="text"
                value={name}
                onChange={handleNameChange}
                placeholder="e.g. Summer Sale Campaign"
                required
              />
              <p className="help-text">Name your landing page</p>
            </div>

            <div className="form-group">
              <label htmlFor="slug">URL Slug</label>
              <input
                id="slug"
                type="text"
                value={slug}
                onChange={(e) => setSlug(e.target.value)}
                placeholder="summer-sale-campaign"
                required
              />
              <p className="help-text">Used in your landing page URL</p>
            </div>

            <div className="form-group">
              <label htmlFor="description">Description</label>
              <textarea
                id="description"
                value={description}
                onChange={(e) => setDescription(e.target.value)}
                placeholder="What is this campaign about?"
                rows={3}
              />
            </div>

            <div className="form-group">
              <label htmlFor="layout">Layout Type</label>
              <select
                id="layout"
                value={layoutType}
                onChange={(e) => setLayoutType(e.target.value)}
              >
                <option value="hero-form">Hero + Form</option>
                <option value="testimonials">Testimonials</option>
                <option value="features">Features</option>
                <option value="cta">Call-to-Action</option>
                <option value="gallery">Gallery</option>
                <option value="custom">Custom</option>
              </select>
              <p className="help-text">Choose a starting layout template</p>
            </div>

            <div className="form-actions">
              <button type="submit" className="btn-primary" disabled={isLoading}>
                {isLoading ? 'Creating...' : 'Create Landing Page'}
              </button>
              <Link href="/dashboard/engagement/landing-pages" className="btn-secondary">
                Cancel
              </Link>
            </div>
          </form>
        </div>
      </div>

      <style jsx>{`
        .page {
          max-width: 1200px;
          margin: 0 auto;
          padding: 2rem;
        }

        .page-header {
          margin-bottom: 2rem;
        }

        .back-link {
          color: #007bff;
          text-decoration: none;
          font-size: 0.95rem;
          display: inline-block;
          margin-bottom: 0.5rem;
        }

        .back-link:hover {
          text-decoration: underline;
        }

        h1 {
          font-size: 1.75rem;
          margin: 0;
        }

        .form-container {
          max-width: 500px;
          background: white;
          border: 1px solid #e0e0e0;
          border-radius: 8px;
          padding: 2rem;
        }

        .form-group {
          margin-bottom: 1.5rem;
        }

        .form-group label {
          display: block;
          font-weight: 600;
          margin-bottom: 0.5rem;
          color: #333;
          font-size: 0.95rem;
        }

        .form-group input,
        .form-group textarea,
        .form-group select {
          width: 100%;
          padding: 0.75rem;
          border: 1px solid #ddd;
          border-radius: 4px;
          font-size: 0.95rem;
          font-family: inherit;
        }

        .form-group input:focus,
        .form-group textarea:focus,
        .form-group select:focus {
          outline: none;
          border-color: #007bff;
          box-shadow: 0 0 0 3px rgba(0, 123, 255, 0.1);
        }

        .help-text {
          font-size: 0.85rem;
          color: #666;
          margin-top: 0.3rem;
          margin-bottom: 0;
        }

        .error-box {
          background: #fee;
          border: 1px solid #fcc;
          border-radius: 4px;
          padding: 1rem;
          color: #c33;
          margin-bottom: 1.5rem;
        }

        .form-actions {
          display: flex;
          gap: 1rem;
          margin-top: 2rem;
        }

        .btn-primary,
        .btn-secondary {
          padding: 0.75rem 1.5rem;
          border-radius: 4px;
          text-decoration: none;
          font-weight: 600;
          cursor: pointer;
          border: none;
          transition: all 0.2s;
        }

        .btn-primary {
          background: #007bff;
          color: white;
        }

        .btn-primary:hover {
          background: #0056b3;
        }

        .btn-primary:disabled {
          opacity: 0.6;
          cursor: not-allowed;
        }

        .btn-secondary {
          background: #f0f0f0;
          color: #333;
          border: 1px solid #ddd;
        }

        .btn-secondary:hover {
          background: #e0e0e0;
        }
      `}</style>
    </>
  );
}
