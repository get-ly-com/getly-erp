import type { ReactNode } from 'react';

// Something to read before going on. The shared .notice is green and means "all good", so this one is amber.
export default function Careful({ children }: { children: ReactNode }) {
  return <p style={{ margin: 0, padding: 'var(--s-3) var(--s-4)', borderRadius: 'var(--r-md)', background: 'var(--warn-soft)', color: 'var(--text)' }}>{children}</p>;
}
