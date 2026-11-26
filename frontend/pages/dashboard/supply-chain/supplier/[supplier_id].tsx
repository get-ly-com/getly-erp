import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import Head from 'next/head';

interface ESGData {
  supplier_id: string;
  supplier_name: string;
  esg_score: number;
  environmental_score: number;
  social_score: number;
  governance_score: number;
  verification_level: string;
  certifications: Array<{
    type: string;
    name: string;
    status: string;
    expiry_date: string;
  }>;
  data_completeness_percent: number;
  carbon_intensity: number;
  renewable_energy_percent: number;
  diversity_score: number;
  last_rating_date: string;
  next_review_date: string;
}

interface ESGCategory {
  label: string;
  score: number;
  details: { label: string; value: number }[];
}

export default function SupplierESGBreakdown() {
  const router = useRouter();
  const { supplier_id } = router.query;
  const [esgData, setEsgData] = useState<ESGData | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!supplier_id) return;

    const fetchESGData = async () => {
      try {
        setLoading(true);
        setError(null);

        const res = await fetch(
          `/api/supply-chain/supplier-esg?supplier_id=${supplier_id}`
        );
        if (!res.ok) throw new Error('Failed to fetch ESG data');
        const data: ESGData[] = await res.json();
        if (data.length > 0) setEsgData(data[0]);
      } catch (err) {
        setError(err instanceof Error ? err.message : 'An error occurred');
      } finally {
        setLoading(false);
      }
    };

    fetchESGData();
  }, [supplier_id]);

  if (loading) {
    return (
      <div className="flex items-center justify-center min-h-screen">
        <div className="text-lg text-gray-600">Loading supplier ESG breakdown...</div>
      </div>
    );
  }

  if (error || !esgData) {
    return (
      <div className="min-h-screen bg-red-50 p-6">
        <div className="text-red-600">
          {error || 'Supplier ESG data not found'}
        </div>
      </div>
    );
  }

  const getVerificationBadgeColor = (level: string) => {
    switch (level) {
      case 'certified':
        return 'bg-green-100 text-green-800 border border-green-300';
      case 'third-party-verified':
        return 'bg-blue-100 text-blue-800 border border-blue-300';
      case 'self-reported':
        return 'bg-yellow-100 text-yellow-800 border border-yellow-300';
      default:
        return 'bg-gray-100 text-gray-800 border border-gray-300';
    }
  };

  const getCertificationStatusColor = (status: string) => {
    switch (status) {
      case 'active':
        return 'bg-green-50 border-l-4 border-green-500';
      case 'expired':
        return 'bg-red-50 border-l-4 border-red-500';
      case 'suspended':
        return 'bg-yellow-50 border-l-4 border-yellow-500';
      default:
        return 'bg-gray-50 border-l-4 border-gray-500';
    }
  };

  const environmentalDetails = [
    { label: 'Carbon Intensity', value: esgData.carbon_intensity },
    {
      label: 'Renewable Energy',
      value: esgData.renewable_energy_percent,
    },
  ];

  const socialDetails = [
    { label: 'Diversity & Inclusion', value: esgData.diversity_score },
  ];

  const getScoreGrade = (score: number) => {
    if (score >= 90) return 'A+';
    if (score >= 80) return 'A';
    if (score >= 70) return 'B+';
    if (score >= 60) return 'B';
    if (score >= 50) return 'C';
    return 'D';
  };

  return (
    <>
      <Head>
        <title>ESG Breakdown - {esgData.supplier_name}</title>
      </Head>

      <div className="min-h-screen bg-gray-50 p-6">
        <div className="max-w-6xl mx-auto">
          {/* Header */}
          <div className="bg-white rounded-lg shadow-sm p-6 mb-6">
            <div className="flex justify-between items-start mb-4">
              <div>
                <h1 className="text-3xl font-bold text-gray-900">
                  {esgData.supplier_name}
                </h1>
                <p className="text-gray-600 text-sm mt-1">
                  ESG Performance Breakdown & Analysis
                </p>
              </div>
              <span
                className={`px-4 py-2 rounded-full font-bold text-lg ${
                  esgData.esg_score >= 70
                    ? 'bg-green-100 text-green-900'
                    : esgData.esg_score >= 50
                    ? 'bg-yellow-100 text-yellow-900'
                    : 'bg-red-100 text-red-900'
                }`}
              >
                {getScoreGrade(esgData.esg_score)}
              </span>
            </div>

            <div className="flex gap-4 mt-4">
              <span className={`px-3 py-1 rounded-full text-sm font-semibold ${getVerificationBadgeColor(esgData.verification_level)}`}>
                {esgData.verification_level.replace(/_/g, ' ').toUpperCase()}
              </span>
              <span className="text-gray-600 text-sm">
                Data Completeness:{' '}
                <span className="font-semibold">
                  {esgData.data_completeness_percent.toFixed(0)}%
                </span>
              </span>
            </div>
          </div>

          {/* ESG Score Cards */}
          <div className="grid grid-cols-1 md:grid-cols-4 gap-4 mb-6">
            <div className={`rounded-lg p-6 text-white ${
              esgData.esg_score >= 70
                ? 'bg-gradient-to-br from-green-500 to-green-600'
                : esgData.esg_score >= 50
                ? 'bg-gradient-to-br from-yellow-500 to-yellow-600'
                : 'bg-gradient-to-br from-red-500 to-red-600'
            }`}>
              <p className="text-sm font-semibold opacity-90">Overall ESG Score</p>
              <p className="text-5xl font-bold mt-2">{esgData.esg_score.toFixed(1)}</p>
              <p className="text-xs opacity-75 mt-2">Out of 100</p>
            </div>

            <div className={`rounded-lg p-6 text-white bg-gradient-to-br from-blue-500 to-blue-600`}>
              <p className="text-sm font-semibold opacity-90">Environmental</p>
              <p className="text-5xl font-bold mt-2">
                {esgData.environmental_score.toFixed(0)}
              </p>
              <p className="text-xs opacity-75 mt-2">Carbon & Emissions</p>
            </div>

            <div className={`rounded-lg p-6 text-white bg-gradient-to-br from-purple-500 to-purple-600`}>
              <p className="text-sm font-semibold opacity-90">Social</p>
              <p className="text-5xl font-bold mt-2">
                {esgData.social_score.toFixed(0)}
              </p>
              <p className="text-xs opacity-75 mt-2">Labor & Welfare</p>
            </div>

            <div className={`rounded-lg p-6 text-white bg-gradient-to-br from-indigo-500 to-indigo-600`}>
              <p className="text-sm font-semibold opacity-90">Governance</p>
              <p className="text-5xl font-bold mt-2">
                {esgData.governance_score.toFixed(0)}
              </p>
              <p className="text-xs opacity-75 mt-2">Transparency & Ethics</p>
            </div>
          </div>

          {/* ESG Details */}
          <div className="grid grid-cols-1 md:grid-cols-3 gap-6 mb-6">
            <div className="bg-white rounded-lg shadow-sm p-6">
              <h3 className="text-lg font-bold text-gray-900 mb-4">🌍 Environmental</h3>
              <div className="space-y-4">
                <div>
                  <div className="flex justify-between mb-2">
                    <span className="text-gray-600 text-sm">Carbon Intensity</span>
                    <span className="font-semibold">
                      {esgData.carbon_intensity.toFixed(2)} kg CO₂/unit
                    </span>
                  </div>
                  <div className="w-full bg-gray-200 rounded-full h-2">
                    <div
                      className="bg-green-500 h-2 rounded-full"
                      style={{
                        width: `${Math.min(
                          (esgData.environmental_score / 100) * 100,
                          100
                        )}%`,
                      }}
                    />
                  </div>
                </div>

                <div>
                  <div className="flex justify-between mb-2">
                    <span className="text-gray-600 text-sm">Renewable Energy</span>
                    <span className="font-semibold">
                      {esgData.renewable_energy_percent.toFixed(0)}%
                    </span>
                  </div>
                  <div className="w-full bg-gray-200 rounded-full h-2">
                    <div
                      className="bg-green-500 h-2 rounded-full"
                      style={{ width: `${esgData.renewable_energy_percent}%` }}
                    />
                  </div>
                </div>

                <div className="bg-green-50 rounded p-3 mt-4">
                  <p className="text-sm text-green-800">
                    <span className="font-semibold">Environmental Score:</span>{' '}
                    {esgData.environmental_score.toFixed(0)}/100
                  </p>
                </div>
              </div>
            </div>

            <div className="bg-white rounded-lg shadow-sm p-6">
              <h3 className="text-lg font-bold text-gray-900 mb-4">👥 Social</h3>
              <div className="space-y-4">
                <div>
                  <div className="flex justify-between mb-2">
                    <span className="text-gray-600 text-sm">
                      Diversity & Inclusion
                    </span>
                    <span className="font-semibold">
                      {esgData.diversity_score.toFixed(0)}%
                    </span>
                  </div>
                  <div className="w-full bg-gray-200 rounded-full h-2">
                    <div
                      className="bg-purple-500 h-2 rounded-full"
                      style={{ width: `${esgData.diversity_score}%` }}
                    />
                  </div>
                </div>

                <div className="bg-purple-50 rounded p-3 mt-4">
                  <p className="text-sm text-purple-800">
                    <span className="font-semibold">Social Score:</span>{' '}
                    {esgData.social_score.toFixed(0)}/100
                  </p>
                </div>

                <div className="text-sm text-gray-600 mt-4">
                  <p>✓ Fair labor practices</p>
                  <p>✓ Employee wellness programs</p>
                  <p>✓ Community engagement</p>
                </div>
              </div>
            </div>

            <div className="bg-white rounded-lg shadow-sm p-6">
              <h3 className="text-lg font-bold text-gray-900 mb-4">🏛️ Governance</h3>
              <div className="space-y-4">
                <div className="bg-indigo-50 rounded p-3">
                  <p className="text-sm text-indigo-800">
                    <span className="font-semibold">Governance Score:</span>{' '}
                    {esgData.governance_score.toFixed(0)}/100
                  </p>
                </div>

                <div className="text-sm text-gray-600 mt-4 space-y-2">
                  <p>✓ Board transparency</p>
                  <p>✓ Ethics training</p>
                  <p>✓ Compliance programs</p>
                  <p>✓ Risk management</p>
                </div>
              </div>
            </div>
          </div>

          {/* Certifications */}
          {esgData.certifications && esgData.certifications.length > 0 && (
            <div className="bg-white rounded-lg shadow-sm p-6 mb-6">
              <h3 className="text-lg font-bold text-gray-900 mb-4">
                ✓ Certifications & Accreditations
              </h3>
              <div className="space-y-3">
                {esgData.certifications.map((cert, idx) => (
                  <div
                    key={idx}
                    className={`rounded-lg p-4 ${getCertificationStatusColor(cert.status)}`}
                  >
                    <div className="flex justify-between items-start">
                      <div>
                        <p className="font-semibold text-gray-900">{cert.name}</p>
                        <p className="text-sm text-gray-600">{cert.type}</p>
                      </div>
                      <span
                        className={`px-3 py-1 rounded-full text-xs font-semibold ${
                          cert.status === 'active'
                            ? 'bg-green-200 text-green-800'
                            : cert.status === 'expired'
                            ? 'bg-red-200 text-red-800'
                            : 'bg-yellow-200 text-yellow-800'
                        }`}
                      >
                        {cert.status.charAt(0).toUpperCase() + cert.status.slice(1)}
                      </span>
                    </div>
                    {cert.expiry_date && (
                      <p className="text-xs text-gray-600 mt-2">
                        Expires:{' '}
                        {new Date(cert.expiry_date).toLocaleDateString()}
                      </p>
                    )}
                  </div>
                ))}
              </div>
            </div>
          )}

          {/* Rating Timeline */}
          <div className="bg-white rounded-lg shadow-sm p-6">
            <h3 className="text-lg font-bold text-gray-900 mb-4">📅 Review Timeline</h3>
            <div className="grid grid-cols-2 gap-4">
              <div className="bg-gradient-to-br from-blue-50 to-blue-100 rounded-lg p-4">
                <p className="text-sm text-gray-600 font-semibold">Last Rating Date</p>
                <p className="text-2xl font-bold text-blue-900 mt-2">
                  {new Date(esgData.last_rating_date).toLocaleDateString()}
                </p>
              </div>
              <div className="bg-gradient-to-br from-purple-50 to-purple-100 rounded-lg p-4">
                <p className="text-sm text-gray-600 font-semibold">
                  Next Review Date
                </p>
                <p className="text-2xl font-bold text-purple-900 mt-2">
                  {new Date(esgData.next_review_date).toLocaleDateString()}
                </p>
              </div>
            </div>
          </div>
        </div>
      </div>
    </>
  );
}
