import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';

export default function HealthcarePage() {
  const { data: patients = [] } = useSuspenseQuery(
    userClient().from('healthcare.patients').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <h1 className="text-2xl font-semibold">Healthcare Management</h1>

      {patients.length === 0 ? (
        <EmptyState
          title="No patients"
          description="Patient records and healthcare data"
        />
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b">
                <th className="text-left py-3 px-4">Patient Name</th>
                <th className="text-left py-3 px-4">ID</th>
                <th className="text-left py-3 px-4">DOB</th>
                <th className="text-left py-3 px-4">Status</th>
              </tr>
            </thead>
            <tbody>
              {patients.map((p: any) => (
                <tr key={p.id} className="border-b hover:bg-gray-50">
                  <td className="py-3 px-4">{p.name}</td>
                  <td className="py-3 px-4">{p.patient_id}</td>
                  <td className="py-3 px-4">{p.dob}</td>
                  <td className="py-3 px-4">{p.status}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </main>
  );
}
