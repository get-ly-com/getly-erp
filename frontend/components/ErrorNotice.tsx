import { plainError } from '../lib/plainError';
// The one error box: announced to screen readers, token-styled, and with a
// "Try again" button when the page can load again.
//   <ErrorNotice message={error} onRetry={load} />
//   <ErrorNotice title="Could not load invoices" message={error} onRetry={load} />
export default function ErrorNotice({ message, onRetry, title }: {
  message?: string | null;
  onRetry?: () => void;
  title?: string;
}) {
  // A title alone is a label, not an error: pages render this unconditionally with message={error}
  if (!message) return null;
  return (
    <div className="error" role="alert" style={{ display: 'flex', alignItems: 'center', gap: 'var(--s-3)', flexWrap: 'wrap' }}>
      <span style={{ flex: '1 1 auto' }}>
        {title && <strong style={{ display: 'block' }}>{title}</strong>}
        {plainError(message)}
      </span>
      {onRetry && <button type="button" className="small always" onClick={onRetry}>Try again</button>}
    </div>
  );
}
