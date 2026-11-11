// A soft error box that is announced to screen readers and, when the page can
// load again, offers a way to try once more.
//   <ErrorNotice message={error} onRetry={() => load()} />
export default function ErrorNotice({ message, onRetry, retryLabel = 'Try again' }: {
  message?: string | null;
  onRetry?: () => void;
  retryLabel?: string;
}) {
  if (!message) return null;
  return (
    <p className="error" role="alert" style={{ display: 'flex', alignItems: 'center', gap: 'var(--s-3)', flexWrap: 'wrap' }}>
      <span style={{ flex: '1 1 auto' }}>{message}</span>
      {onRetry && <button type="button" className="small always" onClick={onRetry}>{retryLabel}</button>}
    </p>
  );
}
