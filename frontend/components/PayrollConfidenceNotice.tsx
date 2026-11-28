// Payroll confidence notice (migration 1665). Warns when the company's tax and contribution figures have not been
// checked against official sources for its home country. Hides itself if the function is missing or errors.
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

type Confidence = { country: string | null; country_name: string | null; status: 'checked' | 'estimate' | 'none' };

const BOX = {
  margin: 0, padding: '10px 12px', borderRadius: 8, color: 'var(--warn)', background: 'var(--warn-soft)',
  border: '1px solid color-mix(in srgb, var(--warn) 25%, transparent)'
};

export function confidenceText(c: Confidence | null) {
  if (!c || c.status === 'checked') return null;
  const where = c.country_name || c.country || 'your country';
  if (c.status === 'none') return `No payroll rules for ${where} yet — enter amounts manually.`;
  return `Estimate — tax and contributions for ${where} haven't been checked against official sources. Check with a local payroll adviser before paying.`;
}

export default function PayrollConfidenceNotice() {
  const [data, setData] = useState<Confidence | null>(null);
  useEffect(() => {
    let live = true;
    rpc<Confidence>('hr', 'payroll_confidence').then((d) => { if (live) setData(d); }).catch(() => { if (live) setData(null); });
    return () => { live = false; };
  }, []);
  const text = confidenceText(data);
  if (!text) return null;
  return <p role="note" style={BOX}>{text}</p>;
}
