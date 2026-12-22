import { useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate } from '@/lib/api';
import { AskGap, askApi } from '@/lib/platformAsk';
import { Section, errorText } from '@/components/admin/AdminKit';

const REASON_LABEL: Record<AskGap['reason'], string> = {
  no_match: 'Not a question it knows',
  ai_declined: 'AI found no match either',
  missing_parameter: 'Missing detail'
};

// Questions that got no answer, so we can see what to add. refreshKey lets the parent reload after a new gap is logged.
export default function AskGaps({ refreshKey = 0, limit = 50 }: { refreshKey?: number; limit?: number }) {
  const [gaps, setGaps] = useState<AskGap[] | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(() => {
    setError('');
    askApi.gaps(limit).then(setGaps).catch((err) => setError(errorText(err)));
  }, [limit]);
  useEffect(() => { load(); }, [load, refreshKey]);

  return (
    <Section title="Questions it could not answer" line="Saved so we know what to add next, most recent first.">
      {error ? <ErrorNotice message={error} onRetry={load} />
        : !gaps ? <SkeletonTable rows={3} columns={4} />
        : gaps.length === 0 ? <EmptyState compact icon="inbox" title="None yet" line="Questions without an answer are listed here." />
        : (
          <div style={{ overflowX: 'auto' }}>
            <table className="table">
              <thead><tr><th scope="col">Question</th><th scope="col">Why</th><th scope="col">Times asked</th><th scope="col">Last asked</th></tr></thead>
              <tbody>
                {gaps.map((g) => (
                  <tr key={g.question + g.first_at}>
                    <td>{g.question}</td>
                    <td>{REASON_LABEL[g.reason] || g.reason}</td>
                    <td>{g.asks}</td>
                    <td>{formatDate(g.last_at)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
    </Section>
  );
}
