import { useState, useEffect } from 'react';
import { useAuth } from '@/lib/auth-context';
import { toast } from 'sonner';

interface EcosystemPartner {
  id: string;
  partner_id: string;
  partner_name: string;
  partner_type: string;
  industry_code: string;
  country_code: string;
  governance_tier: string;
  compliance_score: number;
  rank_in_industry: number;
  violations_90days: number;
  is_active: boolean;
}

export default function EcosystemPartnersPage() {
  const { tenantId } = useAuth();
  const [partners, setPartners] = useState<EcosystemPartner[]>([]);
  const [loading, setLoading] = useState(true);
  const [showAddPartner, setShowAddPartner] = useState(false);

  const [formData, setFormData] = useState({
    partnerId: '',
    partnerName: '',
    partnerType: 'supplier',
    industryCode: '',
    countryCode: '',
    governanceTier: 'standard',
  });

  useEffect(() => {
    loadPartners();
  }, [tenantId]);

  const loadPartners = async () => {
    try {
      setLoading(true);
      const response = await fetch(
        `/api/governance/phase2-leaderboard?tenantId=${tenantId}&limit=1000`
      );
      const data = await response.json();
      if (data.leaderboard) {
        setPartners(data.leaderboard);
      }
    } catch (error) {
      toast.error('Failed to load partners');
    } finally {
      setLoading(false);
    }
  };

  const handleAddPartner = async (e: React.FormEvent) => {
    e.preventDefault();
    try {
      const response = await fetch('/api/governance/phase2-ecosystem-partner-onboard', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          tenantId,
          ...formData,
        }),
      });

      const data = await response.json();
      if (data.success) {
        toast.success('Partner added successfully');
        setFormData({
          partnerId: '',
          partnerName: '',
          partnerType: 'supplier',
          industryCode: '',
          countryCode: '',
          governanceTier: 'standard',
        });
        setShowAddPartner(false);
        await loadPartners();
      } else {
        toast.error(data.error || 'Failed to add partner');
      }
    } catch (error) {
      toast.error('Error adding partner');
    }
  };

  const getScoreColor = (score: number) => {
    if (score >= 90) return 'bg-green-100 text-green-800';
    if (score >= 75) return 'bg-blue-100 text-blue-800';
    if (score >= 60) return 'bg-yellow-100 text-yellow-800';
    return 'bg-red-100 text-red-800';
  };

  const getAutoBlockStatus = (score: number) => {
    return score < 75 ? (
      <span className="px-3 py-1 bg-red-100 text-red-700 rounded-full text-sm font-medium">
        🚫 Auto-Blocked
      </span>
    ) : (
      <span className="px-3 py-1 bg-green-100 text-green-700 rounded-full text-sm font-medium">
        ✅ Active
      </span>
    );
  };

  return (
    <div className="p-8 max-w-7xl mx-auto">
      <div className="flex justify-between items-center mb-6">
        <h1 className="text-3xl font-bold">Ecosystem Partners</h1>
        <button
          onClick={() => setShowAddPartner(!showAddPartner)}
          className="px-4 py-2 bg-blue-600 text-white rounded-lg hover:bg-blue-700"
        >
          + Add Partner
        </button>
      </div>

      {showAddPartner && (
        <div className="mb-6 p-6 bg-gray-50 rounded-lg border">
          <h2 className="text-xl font-bold mb-4">Onboard New Partner</h2>
          <form onSubmit={handleAddPartner} className="grid grid-cols-2 gap-4">
            <input
              type="text"
              placeholder="Partner ID"
              value={formData.partnerId}
              onChange={(e) =>
                setFormData({ ...formData, partnerId: e.target.value })
              }
              className="px-4 py-2 border rounded"
              required
            />
            <input
              type="text"
              placeholder="Partner Name"
              value={formData.partnerName}
              onChange={(e) =>
                setFormData({ ...formData, partnerName: e.target.value })
              }
              className="px-4 py-2 border rounded"
              required
            />
            <select
              value={formData.partnerType}
              onChange={(e) =>
                setFormData({ ...formData, partnerType: e.target.value })
              }
              className="px-4 py-2 border rounded"
            >
              <option value="supplier">Supplier</option>
              <option value="vendor">Vendor</option>
              <option value="customer">Customer</option>
              <option value="partner">Partner</option>
            </select>
            <input
              type="text"
              placeholder="Industry Code"
              value={formData.industryCode}
              onChange={(e) =>
                setFormData({ ...formData, industryCode: e.target.value })
              }
              className="px-4 py-2 border rounded"
            />
            <input
              type="text"
              placeholder="Country Code"
              value={formData.countryCode}
              onChange={(e) =>
                setFormData({ ...formData, countryCode: e.target.value })
              }
              className="px-4 py-2 border rounded"
            />
            <select
              value={formData.governanceTier}
              onChange={(e) =>
                setFormData({ ...formData, governanceTier: e.target.value })
              }
              className="px-4 py-2 border rounded"
            >
              <option value="standard">Standard</option>
              <option value="premium">Premium</option>
              <option value="critical">Critical</option>
            </select>
            <button
              type="submit"
              className="col-span-2 px-4 py-2 bg-green-600 text-white rounded hover:bg-green-700"
            >
              Add Partner
            </button>
          </form>
        </div>
      )}

      {loading ? (
        <div className="text-center py-8">Loading partners...</div>
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full border-collapse">
            <thead>
              <tr className="bg-gray-100">
                <th className="border px-4 py-2 text-left">Rank</th>
                <th className="border px-4 py-2 text-left">Partner Name</th>
                <th className="border px-4 py-2 text-left">Type</th>
                <th className="border px-4 py-2 text-left">Governance Tier</th>
                <th className="border px-4 py-2 text-center">Compliance Score</th>
                <th className="border px-4 py-2 text-center">Violations (90d)</th>
                <th className="border px-4 py-2 text-center">Status</th>
              </tr>
            </thead>
            <tbody>
              {partners.map((partner) => (
                <tr key={partner.id} className="hover:bg-gray-50">
                  <td className="border px-4 py-2 font-bold">
                    #{partner.rank_in_industry || '-'}
                  </td>
                  <td className="border px-4 py-2">{partner.partner_name}</td>
                  <td className="border px-4 py-2 capitalize">{partner.partner_type}</td>
                  <td className="border px-4 py-2 capitalize">
                    <span className="px-2 py-1 bg-blue-100 text-blue-800 rounded">
                      {partner.governance_tier}
                    </span>
                  </td>
                  <td className="border px-4 py-2 text-center">
                    <span
                      className={`px-3 py-1 rounded-full font-bold ${getScoreColor(
                        partner.compliance_score || 0
                      )}`}
                    >
                      {partner.compliance_score?.toFixed(1) || 'N/A'}%
                    </span>
                  </td>
                  <td className="border px-4 py-2 text-center">
                    <span className="font-bold">{partner.violations_90days || 0}</span>
                  </td>
                  <td className="border px-4 py-2 text-center">
                    {getAutoBlockStatus(partner.compliance_score || 0)}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
