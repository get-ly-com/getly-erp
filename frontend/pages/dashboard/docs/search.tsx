import AppShell from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import KnowledgeSearch from '@/components/KnowledgeSearch';
import d from '@/styles/docs.module.css';

// Search across pages, files, contracts and CRM notes (migration 3000)
export default function DocsSearchPage() {
  return (
    <AppShell>
      <div className={`stack ${d.page}`}>
        <DocsNav />
        <div className="page-head">
          <div>
            <h1>Search everything</h1>
            <p className="muted">Find what your company already wrote down: knowledge base pages, files, contracts and CRM notes. Each result links to where it lives.</p>
          </div>
        </div>
        <KnowledgeSearch />
      </div>
    </AppShell>
  );
}
