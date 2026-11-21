import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function ClinicPage() {
  const { data: appointments = [] } = useSuspenseQuery(
    userClient().from('healthcare.appointments').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Clinic Appointments</h1>
        <Link href="/saas/clinic/new" className="btn btn-primary">Schedule appointment</Link>
      </div>

      {appointments.length === 0 ? (
        <EmptyState
          title="No appointments"
          description="Schedule and manage clinic appointments"
          action={{ label: 'Schedule appointment', href: '/saas/clinic/new' }}
        />
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b">
                <th className="text-left py-3 px-4">Patient</th>
                <th className="text-left py-3 px-4">Date</th>
                <th className="text-left py-3 px-4">Time</th>
                <th className="text-left py-3 px-4">Status</th>
              </tr>
            </thead>
            <tbody>
              {appointments.map((a: any) => (
                <tr key={a.id} className="border-b hover:bg-gray-50">
                  <td className="py-3 px-4">{a.patient_name}</td>
                  <td className="py-3 px-4">{new Date(a.appointment_date).toLocaleDateString()}</td>
                  <td className="py-3 px-4">{a.appointment_time}</td>
                  <td className="py-3 px-4">{a.status}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </main>
  );
}
