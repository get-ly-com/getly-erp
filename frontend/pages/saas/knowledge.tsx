import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function KnowledgePage() {
  const { data: articles = [] } = useSuspenseQuery(
    userClient().from('helpdesk.knowledge_articles').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Knowledge Base</h1>
        <Link href="/saas/knowledge/new" className="btn btn-primary">New article</Link>
      </div>

      {articles.length === 0 ? (
        <EmptyState
          title="No articles yet"
          description="Create a knowledge base for your team and customers"
          action={{ label: 'New article', href: '/saas/knowledge/new' }}
        />
      ) : (
        <div className="grid gap-4">
          {articles.map((a: any) => (
            <div key={a.id} className="border rounded-lg p-4 hover:shadow-md">
              <h3 className="font-semibold">{a.title}</h3>
              <p className="text-sm text-gray-600 mt-2">{a.excerpt}</p>
            </div>
          ))}
        </div>
      )}
    </main>
  );
}
