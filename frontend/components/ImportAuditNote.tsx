import Link from 'next/link';
import { useRouter } from 'next/router';

// Arriving from the free audit (?audit=1): say what happens after the import
export default function ImportAuditNote() {
  const router = useRouter();
  if (router.query.audit !== '1') return null;
  return (
    <div className="notice">
      <strong>Your free AI staff audit starts here.</strong> Bring in what you have: customers, invoices, bills, stock or staff. When the import finishes, run the audit and your AI staff check it all once. <Link href="/dashboard/brain/audit">Go to the audit</Link>
    </div>
  );
}
