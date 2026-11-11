// A load failure with a way out: the message, and a button that tries again.
//   {error ? <LoadError message={error} onRetry={load} /> : <Skeleton... />}
export default function LoadError({ message, onRetry, label = 'Try again' }: {
  message: string;
  onRetry?: () => void;
  label?: string;
}) {
  return (
    <div className="error" role="alert" style={{ display: 'flex', gap: 'var(--s-3)', alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap' }}>
      <span>{message}</span>
      {onRetry && <button type="button" className="small always" onClick={onRetry}>{label}</button>}
    </div>
  );
}
