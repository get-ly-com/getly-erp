import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import Head from 'next/head';

interface PassportData {
  passport_id: string;
  passport_number: string;
  product_name: string;
  status: string;
  esg_score: number;
  environmental_score: number;
  social_score: number;
  governance_score: number;
  transparency_score: number;
  carbon_footprint_kg: number;
  tier_1_suppliers: number;
  tier_2_suppliers: number;
  verified_suppliers: number;
  certifications: string[];
  last_verified: string;
  audit_trail_count: number;
}

interface SummaryStat {
  verification_coverage_percent: number;
  critical_issues_count: number;
  high_risk_suppliers: number;
  certifications_count: number;
  total_suppliers: number;
}

export default function ProductPassport() {
  const router = useRouter();
  const { product_id } = router.query;
  const [passport, setPassport] = useState<PassportData | null>(null);
  const [summary, setSummary] = useState<SummaryStat | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!product_id) return;

    const fetchPassportData = async () => {
      try {
        setLoading(true);
        setError(null);

        // Fetch passport data
        const passportRes = await fetch(
          `/api/supply-chain/passport?product_id=${product_id}`
        );
        if (!passportRes.ok) throw new Error('Failed to fetch passport');
        const passportData: PassportData[] = await passportRes.json();
        if (passportData.length > 0) setPassport(passportData[0]);

        // Fetch summary
        const summaryRes = await fetch(
          `/api/supply-chain/passport-summary?product_id=${product_id}`
        );
        if (summaryRes.ok) {
          const summaryData: SummaryStat[] = await summaryRes.json();
          if (summaryData.length > 0) setSummary(summaryData[0]);
        }
      } catch (err) {
        setError(err instanceof Error ? err.message : 'An error occurred');
      } finally {
        setLoading(false);
      }
    };

    fetchPassportData();
  }, [product_id]);

  if (loading) {
    return (
      <div className="flex items-center justify-center min-h-screen">
        <div className="text-lg text-gray-600">Loading supply chain passport...</div>
      </div>
    );
  }

  if (error || !passport) {
    return (
      <div className="min-h-screen bg-red-50 p-6">
        <div className="text-red-600">
          {error || 'Supply chain passport not found'}
        </div>
      </div>
    );
  }

  const getScoreColor = (score: number) => {
    if (score >= 80) return 'bg-green-100 text-green-900';
    if (score >= 60) return 'bg-yellow-100 text-yellow-900';
    if (score >= 40) return 'bg-orange-100 text-orange-900';
    return 'bg-red-100 text-red-900';
  };

  const getStatusColor = (status: string) => {
    switch (status) {
      case 'verified':
        return 'bg-green-100 text-green-800';
      case 'active':
        return 'bg-blue-100 text-blue-800';
      case 'draft':
        return 'bg-gray-100 text-gray-800';
      case 'suspended':
        return 'bg-red-100 text-red-800';
      default:
        return 'bg-gray-100 text-gray-800';
    }
  };

  return (
    <>
      <Head>
        <title>
          Supply Chain Passport - {passport.product_name}
        </title>
      </Head>

      <div className="min-h-screen bg-gray-50 p-6">
        <div className="max-w-6xl mx-auto">
          {/* Header */}
          <div className="bg-white rounded-lg shadow-sm p-6 mb-6">
            <div className="flex justify-between items-start mb-4">
              <div>
                <h1 className="text-3xl font-bold text-gray-900">
                  {passport.product_name}
                </h1>
                <p className="text-gray-600 text-sm mt-1">
                  Passport #{passport.passport_number}
                </p>
              </div>
              <span
                className={`px-4 py-2 rounded-full font-semibold text-sm ${getStatusColor(
                  passport.status
                )}`}
              >
                {passport.status.charAt(0).toUpperCase() + passport.status.slice(1)}
              </span>
            </div>

            {passport.last_verified && (
              <p className="text-gray-600 text-sm">
                Last verified:{' '}
                {new Date(passport.last_verified).toLocaleDateString()}
              </p>
            )}
          </div>

          {/* ESG Scores */}
          <div className="grid grid-cols-1 md:grid-cols-4 gap-4 mb-6">
            <div className={`rounded-lg p-6 text-white ${
              passport.esg_score >= 70
                ? 'bg-gradient-to-br from-green-500 to-green-600'
                : passport.esg_score >= 50
                ? 'bg-gradient-to-br from-yellow-500 to-yellow-600'
                : 'bg-gradient-to-br from-red-500 to-red-600'
            }`}>
              <p className="text-sm font-semibold opacity-90">Overall ESG Score</p>
              <p className="text-5xl font-bold mt-2">{passport.esg_score.toFixed(1)}</p>
              <p className="text-xs opacity-75 mt-2">Out of 100</p>
            </div>

            <div className={`rounded-lg p-6 text-white bg-gradient-to-br from-blue-500 to-blue-600`}>
              <p className="text-sm font-semibold opacity-90">Environmental</p>
              <p className="text-5xl font-bold mt-2">
                {passport.environmental_score.toFixed(0)}
              </p>
              <p className="text-xs opacity-75 mt-2">Carbon & Resources</p>
            </div>

            <div className={`rounded-lg p-6 text-white bg-gradient-to-br from-purple-500 to-purple-600`}>
              <p className="text-sm font-semibold opacity-90">Social</p>
              <p className="text-5xl font-bold mt-2">
                {passport.social_score.toFixed(0)}
              </p>
              <p className="text-xs opacity-75 mt-2">Labor & Community</p>
            </div>

            <div className={`rounded-lg p-6 text-white bg-gradient-to-br from-indigo-500 to-indigo-600`}>
              <p className="text-sm font-semibold opacity-90">Governance</p>
              <p className="text-5xl font-bold mt-2">
                {passport.governance_score.toFixed(0)}
              </p>
              <p className="text-xs opacity-75 mt-2">Transparency & Ethics</p>
            </div>
          </div>

          {/* Carbon Footprint */}
          <div className="bg-white rounded-lg shadow-sm p-6 mb-6">
            <h2 className="text-xl font-bold text-gray-900 mb-4">
              🌍 Carbon Footprint
            </h2>
            <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
              <div className="bg-gradient-to-br from-teal-50 to-teal-100 rounded-lg p-4">
                <p className="text-sm text-gray-700 font-semibold">Total Emissions</p>
                <p className="text-3xl font-bold text-teal-900 mt-2">
                  {(passport.carbon_footprint_kg / 1000).toFixed(2)}
                </p>
                <p className="text-xs text-gray-600 mt-1">metric tonnes CO₂e</p>
              </div>
              <div className="bg-gradient-to-br from-green-50 to-green-100 rounded-lg p-4">
                <p className="text-sm text-gray-700 font-semibold">Carbon Intensity</p>
                <p className="text-3xl font-bold text-green-900 mt-2">
                  {(passport.carbon_footprint_kg / (passport.tier_1_suppliers || 1)).toFixed(2)}
                </p>
                <p className="text-xs text-gray-600 mt-1">kg per supplier tier</p>
              </div>
              <div className="bg-gradient-to-br from-blue-50 to-blue-100 rounded-lg p-4">
                <p className="text-sm text-gray-700 font-semibold">Verification Level</p>
                <p className="text-3xl font-bold text-blue-900 mt-2">
                  {summary ? summary.verification_coverage_percent.toFixed(0) : 0}%
                </p>
                <p className="text-xs text-gray-600 mt-1">suppliers verified</p>
              </div>
            </div>
          </div>

          {/* Supply Chain Overview */}
          <div className="grid grid-cols-1 md:grid-cols-2 gap-6 mb-6">
            <div className="bg-white rounded-lg shadow-sm p-6">
              <h3 className="text-lg font-bold text-gray-900 mb-4">
                📊 Supply Chain Network
              </h3>
              <div className="space-y-3">
                <div className="flex justify-between items-center border-b pb-2">
                  <span className="text-gray-600">Tier 1 Suppliers</span>
                  <span className="font-bold text-lg">{passport.tier_1_suppliers}</span>
                </div>
                <div className="flex justify-between items-center border-b pb-2">
                  <span className="text-gray-600">Tier 2 Suppliers</span>
                  <span className="font-bold text-lg">{passport.tier_2_suppliers}</span>
                </div>
                <div className="flex justify-between items-center border-b pb-2">
                  <span className="text-gray-600">Verified Suppliers</span>
                  <span className="font-bold text-lg text-green-600">
                    {passport.verified_suppliers}
                  </span>
                </div>
                <div className="flex justify-between items-center">
                  <span className="text-gray-600">Total in Network</span>
                  <span className="font-bold text-lg">
                    {passport.tier_1_suppliers + passport.tier_2_suppliers}
                  </span>
                </div>
              </div>
            </div>

            <div className="bg-white rounded-lg shadow-sm p-6">
              <h3 className="text-lg font-bold text-gray-900 mb-4">
                ✓ Compliance & Certifications
              </h3>
              <div className="space-y-3">
                {passport.certifications && passport.certifications.length > 0 ? (
                  <div className="flex flex-wrap gap-2">
                    {passport.certifications.map((cert: string, idx: number) => (
                      <span
                        key={idx}
                        className="bg-green-100 text-green-800 text-xs font-semibold px-3 py-1 rounded-full"
                      >
                        {cert}
                      </span>
                    ))}
                  </div>
                ) : (
                  <p className="text-gray-600 text-sm">No certifications recorded</p>
                )}
                <p className="text-gray-600 text-sm mt-4">
                  <span className="font-semibold">Total Certifications:</span>{' '}
                  {summary?.certifications_count || 0}
                </p>
              </div>
            </div>
          </div>

          {/* Risk & Audit Info */}
          <div className="grid grid-cols-1 md:grid-cols-3 gap-4 mb-6">
            <div className="bg-white rounded-lg shadow-sm p-4">
              <div className="flex items-center justify-between">
                <span className="text-gray-600 font-semibold">Audit Records</span>
                <span className="text-2xl font-bold text-gray-900">
                  {passport.audit_trail_count}
                </span>
              </div>
            </div>
            <div className="bg-white rounded-lg shadow-sm p-4">
              <div className="flex items-center justify-between">
                <span className="text-gray-600 font-semibold">High Risk Suppliers</span>
                <span
                  className={`text-2xl font-bold ${
                    summary && summary.high_risk_suppliers > 0
                      ? 'text-red-600'
                      : 'text-green-600'
                  }`}
                >
                  {summary?.high_risk_suppliers || 0}
                </span>
              </div>
            </div>
            <div className="bg-white rounded-lg shadow-sm p-4">
              <div className="flex items-center justify-between">
                <span className="text-gray-600 font-semibold">Critical Issues</span>
                <span
                  className={`text-2xl font-bold ${
                    summary && summary.critical_issues_count > 0
                      ? 'text-orange-600'
                      : 'text-green-600'
                  }`}
                >
                  {summary?.critical_issues_count || 0}
                </span>
              </div>
            </div>
          </div>

          {/* Transparency Score */}
          <div className="bg-white rounded-lg shadow-sm p-6">
            <h3 className="text-lg font-bold text-gray-900 mb-4">
              🔍 Transparency Score
            </h3>
            <div className="flex items-center gap-6">
              <div className="relative w-32 h-32">
                <svg viewBox="0 0 36 36" className="w-32 h-32 transform -rotate-90">
                  <circle
                    cx="18"
                    cy="18"
                    r="16"
                    fill="none"
                    stroke="#e5e7eb"
                    strokeWidth="2"
                  />
                  <circle
                    cx="18"
                    cy="18"
                    r="16"
                    fill="none"
                    stroke={
                      passport.transparency_score >= 70
                        ? '#10b981'
                        : passport.transparency_score >= 50
                        ? '#f59e0b'
                        : '#ef4444'
                    }
                    strokeWidth="2"
                    strokeDasharray={`${passport.transparency_score} 100`}
                    strokeLinecap="round"
                  />
                </svg>
                <div className="absolute inset-0 flex items-center justify-center">
                  <span className="text-2xl font-bold text-gray-900">
                    {passport.transparency_score.toFixed(0)}
                  </span>
                </div>
              </div>
              <div>
                <p className="text-gray-700 text-sm">
                  This product has {passport.transparency_score.toFixed(0)}% supply chain
                  transparency. All suppliers are tracked and their ESG performance is
                  monitored through our verification network.
                </p>
              </div>
            </div>
          </div>
        </div>
      </div>
    </>
  );
}
