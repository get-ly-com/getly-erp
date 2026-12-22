import { useEffect, useState } from 'react';
import p from '@/styles/portal.module.css';

// The company's logo, or its first letter when there is no logo or it doesn't load. The name is always written next to it.
export default function PortalLogo({ url, company }: { url?: string | null; company: string }) {
  const [broken, setBroken] = useState(false);
  useEffect(() => { setBroken(false); }, [url]);
  if (url && !broken) return <img src={url} alt="" className={p.logoImage} referrerPolicy="no-referrer" onError={() => setBroken(true)} />;
  return <div className={p.logoLetter} aria-hidden="true">{(company || '?').charAt(0).toUpperCase()}</div>;
}
