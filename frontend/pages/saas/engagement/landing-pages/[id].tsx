import React, { useState, useEffect } from 'react';
import { useRouter } from 'next/router';
import Head from 'next/head';
import EngagementNav from '@/components/EngagementNav';
import { PageBuilder, PageSection } from '@/components/PageBuilder';
import { FormBuilder } from '@/components/FormBuilder';
import { generateCopyVariants } from '@/lib/ai-copywrite';

export default function EditLandingPage() {
  const router = useRouter();
  const { id } = router.query;

  const [landing_page, setLandingPage] = useState<any>(null);
  const [sections, setSections] = useState<PageSection[]>([]);
  const [isLoading, setIsLoading] = useState(true);
  const [error, setError] = useState('');
  const [isSaving, setIsSaving] = useState(false);
  const [activeTab, setActiveTab] = useState<'page' | 'form' | 'copy'>('page');
  const [showPublishModal, setShowPublishModal] = useState(false);

  useEffect(() => {
    if (!id) return;

    async function fetchLandingPage() {
      try {
        const response = await fetch(`/api/engagement/landing-pages?id=${id}`);
        if (!response.ok) throw new Error('Not found');

        const data = await response.json();
        setLandingPage(data);
        setSections(data.sections || []);
      } catch (err) {
        setError(err instanceof Error ? err.message : 'Failed to load');
      } finally {
        setIsLoading(false);
      }
    }

    fetchLandingPage();
  }, [id]);

  const handleSave = async () => {
    if (!landing_page) return;

    setIsSaving(true);
    try {
      const response = await fetch(`/api/engagement/landing-pages?id=${landing_page.id}`, {
        method: 'PATCH',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          sections,
        }),
      });

      if (!response.ok) throw new Error('Save failed');
      setError('');
      // Show success message
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Save failed');
    } finally {
      setIsSaving(false);
    }
  };

  const handlePublish = async () => {
    if (!landing_page) return;

    setIsSaving(true);
    try {
      const response = await fetch(`/api/engagement/landing-pages?id=${landing_page.id}`, {
        method: 'PATCH',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          status: 'published',
          sections,
        }),
      });

      if (!response.ok) throw new Error('Publish failed');

      setLandingPage({ ...landing_page, status: 'published' });
      setShowPublishModal(false);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Publish failed');
    } finally {
      setIsSaving(false);
    }
  };

  const handleGenerateCopy = async (section_id: string, variant_type: string) => {
    if (!landing_page) return;

    try {
      const section = sections.find(s => s.id === section_id);
      if (!section) return;

      const variants = await generateCopyVariants({
        landing_page_id: landing_page.id,
        section_id,
        variant_type: variant_type as any,
        current_content: section.content,
      });

      // Show variants to user (could display in a modal)
      console.log('Generated variants:', variants);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Generation failed');
    }
  };

  if (isLoading) return <div className="loading">Loading...</div>;
  if (error) return <div className="error">{error}</div>;
  if (!landing_page) return <div className="error">Landing page not found</div>;

  const pageUrl = `${process.env.NEXT_PUBLIC_APP_URL || 'https://app.get-ly.com'}/${landing_page.tenant_id}/landing/${landing_page.slug}`;

  return (
    <>
      <Head>
        <title>Edit Landing Page • Engagement • Get-ly</title>
      </Head>
      <EngagementNav />

      <div className="editor-page">
        <div className="editor-header">
          <div className="editor-title">
            <h1>{landing_page.name}</h1>
            <span className={`status ${landing_page.status}`}>{landing_page.status}</span>
          </div>

          <div className="editor-actions">
            <button className="btn-secondary" onClick={handleSave} disabled={isSaving}>
              {isSaving ? 'Saving...' : '💾 Save'}
            </button>
            {landing_page.status !== 'published' && (
              <button className="btn-primary" onClick={() => setShowPublishModal(true)}>
                📤 Publish
              </button>
            )}
            {landing_page.status === 'published' && (
              <a
                href={pageUrl}
                target="_blank"
                rel="noopener noreferrer"
                className="btn-secondary"
              >
                👁️ View Live
              </a>
            )}
          </div>
        </div>

        <div className="editor-tabs">
          <button
            className={`tab ${activeTab === 'page' ? 'active' : ''}`}
            onClick={() => setActiveTab('page')}
          >
            📄 Page Builder
          </button>
          <button
            className={`tab ${activeTab === 'form' ? 'active' : ''}`}
            onClick={() => setActiveTab('form')}
          >
            📝 Form
          </button>
          <button
            className={`tab ${activeTab === 'copy' ? 'active' : ''}`}
            onClick={() => setActiveTab('copy')}
          >
            ✨ AI Copy
          </button>
        </div>

        <div className="editor-content">
          {activeTab === 'page' && (
            <div className="tab-panel">
              <PageBuilder
                sections={sections}
                onChange={setSections}
                editable={true}
              />
            </div>
          )}

          {activeTab === 'form' && (
            <div className="tab-panel">
              <FormBuilder onChange={() => {}} />
            </div>
          )}

          {activeTab === 'copy' && (
            <div className="tab-panel">
              <div className="copy-panel">
                <h2>AI Copy Generator</h2>
                <p>Generate compelling copy variants for your landing page sections.</p>
                <div className="sections-list">
                  {sections.map(section => (
                    <div key={section.id} className="section-copy">
                      <h3>{section.title}</h3>
                      <div className="copy-buttons">
                        <button onClick={() => handleGenerateCopy(section.id, 'headline')}>
                          Generate Headline
                        </button>
                        <button onClick={() => handleGenerateCopy(section.id, 'cta')}>
                          Generate CTA
                        </button>
                        <button onClick={() => handleGenerateCopy(section.id, 'body')}>
                          Generate Body
                        </button>
                      </div>
                    </div>
                  ))}
                </div>
              </div>
            </div>
          )}
        </div>

        {showPublishModal && (
          <div className="modal-overlay">
            <div className="modal">
              <h2>Publish Landing Page?</h2>
              <p>Once published, your landing page will be live and accepting leads.</p>
              <div className="modal-actions">
                <button className="btn-primary" onClick={handlePublish}>
                  Publish
                </button>
                <button className="btn-secondary" onClick={() => setShowPublishModal(false)}>
                  Cancel
                </button>
              </div>
            </div>
          </div>
        )}
      </div>

      <style jsx>{`
        .editor-page {
          height: 100vh;
          display: flex;
          flex-direction: column;
          background: #f5f5f5;
        }

        .editor-header {
          display: flex;
          justify-content: space-between;
          align-items: center;
          padding: 1.5rem 2rem;
          background: white;
          border-bottom: 1px solid #e0e0e0;
        }

        .editor-title {
          display: flex;
          align-items: center;
          gap: 1rem;
        }

        .editor-title h1 {
          margin: 0;
          font-size: 1.5rem;
        }

        .status {
          padding: 0.3rem 0.8rem;
          border-radius: 20px;
          font-size: 0.85rem;
          font-weight: 600;
        }

        .status.draft {
          background: #ffeaa7;
          color: #d63031;
        }

        .status.published {
          background: #d4edda;
          color: #155724;
        }

        .editor-actions {
          display: flex;
          gap: 1rem;
        }

        .btn-primary,
        .btn-secondary {
          padding: 0.6rem 1.2rem;
          border-radius: 4px;
          border: none;
          cursor: pointer;
          font-weight: 600;
          text-decoration: none;
          display: inline-block;
        }

        .btn-primary {
          background: #007bff;
          color: white;
        }

        .btn-primary:hover {
          background: #0056b3;
        }

        .btn-secondary {
          background: #f0f0f0;
          color: #333;
          border: 1px solid #ddd;
        }

        .editor-tabs {
          display: flex;
          gap: 0;
          padding: 0 2rem;
          background: white;
          border-bottom: 1px solid #e0e0e0;
        }

        .tab {
          padding: 1rem 1.5rem;
          background: none;
          border: none;
          cursor: pointer;
          font-weight: 500;
          color: #666;
          border-bottom: 3px solid transparent;
          transition: all 0.2s;
        }

        .tab:hover {
          color: #333;
        }

        .tab.active {
          color: #007bff;
          border-bottom-color: #007bff;
        }

        .editor-content {
          flex: 1;
          overflow: auto;
          padding: 2rem;
        }

        .tab-panel {
          background: white;
          border-radius: 8px;
          padding: 2rem;
        }

        .copy-panel {
          max-width: 1000px;
        }

        .copy-panel h2 {
          margin-top: 0;
        }

        .sections-list {
          margin-top: 2rem;
        }

        .section-copy {
          padding: 1.5rem;
          border: 1px solid #e0e0e0;
          border-radius: 4px;
          margin-bottom: 1rem;
        }

        .section-copy h3 {
          margin-top: 0;
        }

        .copy-buttons {
          display: flex;
          gap: 0.5rem;
          flex-wrap: wrap;
        }

        .copy-buttons button {
          padding: 0.5rem 1rem;
          background: #f0f0f0;
          border: 1px solid #ddd;
          border-radius: 4px;
          cursor: pointer;
          font-size: 0.9rem;
        }

        .copy-buttons button:hover {
          background: #e0e0e0;
        }

        .modal-overlay {
          position: fixed;
          top: 0;
          left: 0;
          right: 0;
          bottom: 0;
          background: rgba(0, 0, 0, 0.5);
          display: flex;
          align-items: center;
          justify-content: center;
          z-index: 1000;
        }

        .modal {
          background: white;
          border-radius: 8px;
          padding: 2rem;
          max-width: 400px;
        }

        .modal h2 {
          margin-top: 0;
        }

        .modal-actions {
          display: flex;
          gap: 1rem;
          margin-top: 2rem;
        }

        .error {
          padding: 2rem;
          color: #c33;
          background: #fee;
          border-radius: 8px;
        }

        .loading {
          padding: 2rem;
          text-align: center;
          color: #666;
        }
      `}</style>
    </>
  );
}
