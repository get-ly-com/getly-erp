import React, { useState, useEffect } from 'react';
import Head from 'next/head';
import Link from 'next/link';
import EngagementNav from '@/components/EngagementNav';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function LandingPages() {
  const [pages, setPages] = useState<any[]>([]);
  const [isLoading, setIsLoading] = useState(true);
  const [error, setError] = useState('');

  useEffect(() => {
    async function fetchPages() {
      try {
        const response = await fetch('/api/engagement/landing-pages');
        if (!response.ok) throw new Error('Failed to load');

        const data = await response.json();
        setPages(data);
      } catch (err) {
        setError(err instanceof Error ? err.message : 'Failed to load');
      } finally {
        setIsLoading(false);
      }
    }

    fetchPages();
  }, []);

  const handleDelete = async (id: string) => {
    if (!(await confirmDialog('Delete this landing page?'))) return;

    try {
      const response = await fetch(`/api/engagement/landing-pages?id=${id}`, {
        method: 'DELETE',
      });

      if (!response.ok) throw new Error('Delete failed');

      setPages(pages.filter(p => p.id !== id));
    } catch (err) {
      alert(err instanceof Error ? err.message : 'Delete failed');
    }
  };

  return (
    <>
      <Head>
        <title>Landing Pages • Engagement • Get-ly</title>
      </Head>
      <EngagementNav />

      <div className="page">
        <div className="page-header">
          <h1>Landing Pages</h1>
          <Link href="/dashboard/engagement/landing-pages/new" className="btn-primary">
            + New Landing Page
          </Link>
        </div>

        {isLoading && <div className="loading">Loading...</div>}

        {error && <div className="error-box">{error}</div>}

        {!isLoading && pages.length === 0 && (
          <div className="empty-state">
            <h2>No landing pages yet</h2>
            <p>Create your first landing page to start capturing leads.</p>
            <Link href="/dashboard/engagement/landing-pages/new" className="btn-primary">
              Create Landing Page
            </Link>
          </div>
        )}

        {!isLoading && pages.length > 0 && (
          <div className="pages-grid">
            {pages.map(page => (
              <div key={page.id} className="page-card">
                <div className="card-header">
                  <h3>{page.name}</h3>
                  <span className={`status ${page.status}`}>{page.status}</span>
                </div>

                <div className="card-body">
                  <p className="description">{page.description}</p>
                  <div className="meta">
                    <span>📁 {page.layout_type}</span>
                    <span>📅 {new Date(page.created_at).toLocaleDateString()}</span>
                  </div>
                </div>

                <div className="card-actions">
                  <Link href={`/dashboard/engagement/landing-pages/${page.id}`} className="btn-secondary">
                    Edit
                  </Link>
                  {page.status === 'published' && (
                    <a
                      href={`/${page.tenant_id}/landing/${page.slug}`}
                      target="_blank"
                      rel="noopener noreferrer"
                      className="btn-secondary"
                    >
                      View
                    </a>
                  )}
                  <button
                    className="btn-danger"
                    onClick={() => handleDelete(page.id)}
                  >
                    Delete
                  </button>
                </div>
              </div>
            ))}
          </div>
        )}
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

        .page-header h1 {
          margin: 0;
          font-size: 1.75rem;
        }

        .btn-primary {
          padding: 0.75rem 1.5rem;
          background: #007bff;
          color: white;
          text-decoration: none;
          border-radius: 4px;
          font-weight: 600;
          cursor: pointer;
          border: none;
        }

        .btn-primary:hover {
          background: #0056b3;
        }

        .empty-state {
          text-align: center;
          padding: 3rem 2rem;
          background: white;
          border-radius: 8px;
        }

        .empty-state h2 {
          font-size: 1.5rem;
          margin-top: 0;
        }

        .empty-state p {
          color: #666;
          margin-bottom: 1.5rem;
        }

        .loading,
        .error-box {
          padding: 2rem;
          text-align: center;
          border-radius: 8px;
          background: white;
        }

        .error-box {
          background: #fee;
          color: #c33;
          border: 1px solid #fcc;
        }

        .pages-grid {
          display: grid;
          grid-template-columns: repeat(auto-fill, minmax(300px, 1fr));
          gap: 1.5rem;
        }

        .page-card {
          background: white;
          border: 1px solid #e0e0e0;
          border-radius: 8px;
          overflow: hidden;
          transition: all 0.2s;
        }

        .page-card:hover {
          box-shadow: 0 4px 12px rgba(0, 0, 0, 0.1);
          transform: translateY(-2px);
        }

        .card-header {
          padding: 1rem;
          border-bottom: 1px solid #e0e0e0;
          display: flex;
          justify-content: space-between;
          align-items: start;
        }

        .card-header h3 {
          margin: 0;
          flex: 1;
          font-size: 1.1rem;
        }

        .status {
          padding: 0.3rem 0.8rem;
          border-radius: 20px;
          font-size: 0.8rem;
          font-weight: 600;
          white-space: nowrap;
        }

        .status.draft {
          background: #ffeaa7;
          color: #d63031;
        }

        .status.published {
          background: #d4edda;
          color: #155724;
        }

        .status.archived {
          background: #e2e3e5;
          color: #383d41;
        }

        .card-body {
          padding: 1rem;
        }

        .description {
          margin: 0 0 1rem 0;
          color: #666;
          font-size: 0.95rem;
        }

        .meta {
          display: flex;
          gap: 1rem;
          font-size: 0.85rem;
          color: #999;
        }

        .card-actions {
          display: flex;
          gap: 0.5rem;
          padding: 1rem;
          border-top: 1px solid #e0e0e0;
        }

        .btn-secondary,
        .btn-danger {
          flex: 1;
          padding: 0.5rem;
          border: 1px solid #ddd;
          border-radius: 4px;
          text-decoration: none;
          text-align: center;
          font-size: 0.9rem;
          cursor: pointer;
          background: white;
          color: #333;
          transition: all 0.2s;
        }

        .btn-secondary:hover {
          background: #f0f0f0;
          border-color: #999;
        }

        .btn-danger {
          color: #c33;
          border-color: #fcc;
        }

        .btn-danger:hover {
          background: #fee;
          border-color: #c33;
        }
      `}</style>
    </>
  );
}
