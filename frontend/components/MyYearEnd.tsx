import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// The signed-in person's own year-end statements (P60, W-2, EA...), migration 1147
export default function MyYearEnd({ className }: { className?: string }) {
  const [data, setData] = useState<any>(null);
  useEffect(() => { rpc<any>('hr', 'my_year_end', {}).then(setData).catch(() => setData(null)); }, []);
  if (!data?.employee_id || !data.years?.length) return null;
  const label = (y: any) => y.year_start.slice(0, 4) === y.year_end.slice(0, 4) ? y.year_end.slice(0, 4) : `${y.year_start.slice(0, 4)}/${y.year_end.slice(2, 4)}`;
  return (
    <div className={className}>
      <span className="muted small">{data.form?.code || 'Year-end'}</span>
      {data.years.map((y: any) => (
        <Link key={y.year_end} className="chip" href={`/dashboard/hr/year-end?employee=${data.employee_id}&year=${y.year_end}`}
          title={y.complete ? 'Final figures for the tax year' : 'The year is not over yet: figures so far'}>
          {label(y)}{y.complete ? '' : ' (so far)'}
        </Link>
      ))}
    </div>
  );
}
