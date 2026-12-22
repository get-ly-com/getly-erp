import Link from 'next/link';
import type { CheckKind, summarise } from '@/lib/leadChecks';
import { plural } from '@/lib/format';
import styles from '@/styles/crm.module.css';

// The leads API returns at most this many rows, newest first
const LOAD_LIMIT = 1000;

// One line above the Leads list saying what needs fixing, with a button for each problem
export default function LeadChecksNotice({ counts, loaded, onShow }: {
  counts: ReturnType<typeof summarise>;
  loaded: number;
  onShow: (check: CheckKind) => void;
}) {
  if (!counts.total) return null;

  return (
    <div className={styles.attention} role="note">
      <span className="grow">
        <strong>{plural(counts.total, 'open lead')} {counts.total === 1 ? 'needs' : 'need'} fixing.</strong>
        {loaded >= LOAD_LIMIT && ` Checked the newest ${loaded.toLocaleString()} leads.`}
      </span>
      {counts.unreachable > 0 && <button type="button" onClick={() => onShow('unreachable')}>No email or phone ({counts.unreachable})</button>}
      {counts.no_owner > 0 && <button type="button" onClick={() => onShow('no_owner')}>No owner ({counts.no_owner})</button>}
      {counts.duplicate > 0 && <button type="button" onClick={() => onShow('duplicate')}>Possible duplicates ({counts.duplicate})</button>}
      {counts.duplicate > 0 && <Link href="/dashboard/crm/duplicates">Review and merge</Link>}
    </div>
  );
}
