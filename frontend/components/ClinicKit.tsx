import { ReactNode, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';

// Shared pieces for the clinical records pages (patients, dental, vet, lab).
// Every call goes through scheduler.clinic_* database functions, which check clinical access and log reads.

export type ClinicOverview = {
  level: 'manage' | 'write' | 'read' | null;
  can_write?: boolean;
  can_manage?: boolean;
  patients?: number;
  animals?: number;
  vaccines_due?: number;
  samples_open?: number;
  claims_open?: number;
  team?: { user_id: string; email: string; role: string; granted: boolean; can_write: boolean; granted_at: string | null }[];
};

export const clinic = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('scheduler', `clinic_${name}`, params);

export function useClinicOverview() {
  const [overview, setOverview] = useState<ClinicOverview | null>(null);
  const [error, setError] = useState('');
  const load = () => clinic<ClinicOverview>('overview').then((o) => { setOverview(o); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => {
    load();
  }, []);
  return { overview, error, reload: load };
}

// Shows a friendly "ask for access" panel when the person has no clinical grant
export function ClinicGate({ overview, error, children, reload }: { overview: ClinicOverview | null; error: string; children: ReactNode; reload?: () => void }) {
  if (error) return <ErrorNotice title="Patient records didn’t load" message={error} onRetry={reload || (() => window.location.reload())} />;
  if (!overview) return <div className="card" role="status" aria-label="Loading patient records"><SkeletonTable rows={5} columns={4} /></div>;
  if (!overview.level) {
    return (
      <div className="card">
        <EmptyState icon="governance" title="Patient records are private"
          line="Only owners, admins and team members given clinical access can open them. Ask an owner or admin to add you on the Clinical page." />
      </div>
    );
  }
  return <>{children}</>;
}

export const dateText = (value?: string | null) => (value ? new Date(value.length === 10 ? `${value}T00:00:00` : value).toLocaleDateString() : '—');
export const dateTimeText = (value?: string | null) => (value ? new Date(value).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : '—');

export const ageText = (dob?: string | null) => {
  if (!dob) return '';
  const born = new Date(`${dob}T00:00:00`);
  const now = new Date();
  let years = now.getFullYear() - born.getFullYear();
  if (now < new Date(now.getFullYear(), born.getMonth(), born.getDate())) years -= 1;
  if (years >= 2) return `${years} years`;
  const months = (now.getFullYear() - born.getFullYear()) * 12 + now.getMonth() - born.getMonth() - (now.getDate() < born.getDate() ? 1 : 0);
  return `${Math.max(0, months)} months`;
};

export const SAMPLE_STATUS: Record<string, string> = {
  ordered: 'Ordered', collected: 'Collected', received: 'At the lab', testing: 'Testing', resulted: 'Results in', reported: 'Report released', cancelled: 'Cancelled'
};
export const SAMPLE_BADGE: Record<string, string> = {
  ordered: 'pending', collected: 'sent', received: 'sent', testing: 'waiting', resulted: 'approved', reported: 'paid', cancelled: 'cancelled'
};
export const CLAIM_STATUS: Record<string, string> = {
  draft: 'Draft', submitted: 'Submitted', approved: 'Approved', part_paid: 'Part paid', paid: 'Paid', rejected: 'Rejected'
};
export const CLAIM_BADGE: Record<string, string> = {
  draft: 'pending', submitted: 'sent', approved: 'approved', part_paid: 'partial', paid: 'paid', rejected: 'rejected'
};
export const FLAG_TEXT: Record<string, string> = { low: 'Low', high: 'High', normal: 'Normal', abnormal: 'Abnormal' };

// FDI tooth numbers, laid out as the dentist sees the mouth (patient's right on the left)
export const UPPER = ['18', '17', '16', '15', '14', '13', '12', '11', '21', '22', '23', '24', '25', '26', '27', '28'];
export const LOWER = ['48', '47', '46', '45', '44', '43', '42', '41', '31', '32', '33', '34', '35', '36', '37', '38'];
