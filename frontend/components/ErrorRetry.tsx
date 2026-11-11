// A failed load, said plainly, with a way to try again.
//   <ErrorRetry message={error} onRetry={load} />
export default function ErrorRetry({ message, onRetry, label = 'Try again' }: {
  message: string;
  onRetry?: () => void;
  label?: string;
}) {
  return (
    <p className="error" role="alert">
      {message || 'Something went wrong while loading.'}
      {onRetry && <> <button type="button" className="small always" onClick={onRetry}>{label}</button></>}
    </p>
  );
}
