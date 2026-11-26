import { useCallback, useEffect, useMemo, useState } from 'react';
import { useRouter } from 'next/router';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { rpc } from '@/lib/db';
import { toast } from '@/components/Toast';
import s from '@/styles/dashboards.module.css';

type RiskSignal = {
  id: string;
  network_id: string;
  node_id: string | null;
  risk_type: string;
  severity: string;
  detected_at: string;
  impact_start_date: string | null;
  impact_end_date: string | null;
  estimated_impact_value: number | null;
  probability_percent: number;
  confidence_score: number;
  status: string;
  mitigation_plan: string | null;
  source_data: any;
};

type AlertHistory = {
  id: string;
  network_id: string;
  rule_id: string;
  alert_type: string;
  time_horizon: string;
  severity: string;
  trigger_metric: string | null;
  trigger_value: number | null;
  trigger_threshold: number | null;
  affected_nodes: string[];
  affected_products: string[];
  estimated_impact_value: number | null;
  status: string;
  alert_message: string;
  recommendation: string | null;
  created_at: string;
  sent_at: string;
  read_at: string | null;
};

type ForecastData = {
  product_category: string;
  current_price: number;
  forecast_30d_price: number | null;
  forecast_60d_price: number | null;
  forecast_90d_price: number | null;
  predicted_change_30d: number | null;
  predicted_change_60d: number | null;
  predicted_change_90d: number | null;
  confidence_score: number;
};

const severityOrder = { critical: 0, high: 1, medium: 2, low: 3 };
const timeHorizonOrder = { '30d': 0, '60d': 1, '90d': 2 };

export default function SupplyChainAlerts() {
  return <AppShell><SupplyChainAlertsApp /></AppShell>;
}

function SupplyChainAlertsApp() {
  const router = useRouter();
  const [networks, setNetworks] = useState<any[]>([]);
  const [selectedNetworkId, setSelectedNetworkId] = useState<string | null>(null);
  const [alerts, setAlerts] = useState<AlertHistory[]>([]);
  const [riskSignals, setRiskSignals] = useState<RiskSignal[]>([]);
  const [forecasts, setForecasts] = useState<ForecastData[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [filterSeverity, setFilterSeverity] = useState<string | null>(null);
  const [filterTimeHorizon, setFilterTimeHorizon] = useState<string | null>(null);
  const [filterStatus, setFilterStatus] = useState<string | null>('new');
  const [activeTab, setActiveTab] = useState<'alerts' | 'signals' | 'forecasts'>('alerts');

  // Load networks
  useEffect(() => {
    async function loadNetworks() {
      try {
        const { data, error: err } = await rpc('select', {
          schema: 'supply_chain',
          table: 'networks',
          eq: { status: 'active' },
          limit: 50
        });

        if (err) throw err;
        setNetworks(data || []);
        if (data && data.length > 0) {
          setSelectedNetworkId(data[0].id);
        }
      } catch (err: any) {
        setError(err.message);
        toast.error('Failed to load networks');
      }
    }

    loadNetworks();
  }, []);

  // Load alerts when network is selected
  useEffect(() => {
    if (!selectedNetworkId) return;

    async function loadAlerts() {
      try {
        setLoading(true);
        const { data, error: err } = await rpc('select', {
          schema: 'supply_chain',
          table: 'alert_history',
          eq: {
            network_id: selectedNetworkId,
            ...(filterStatus && { status: filterStatus })
          },
          order: 'created_at',
          order_direction: 'desc',
          limit: 100
        });

        if (err) throw err;

        let filtered = (data || []) as AlertHistory[];
        if (filterSeverity) {
          filtered = filtered.filter(a => a.severity === filterSeverity);
        }
        if (filterTimeHorizon) {
          filtered = filtered.filter(a => a.time_horizon === filterTimeHorizon);
        }

        // Sort by severity then time horizon
        filtered.sort((a, b) => {
          const sevCmp = (severityOrder[a.severity as keyof typeof severityOrder] ?? 999) -
                        (severityOrder[b.severity as keyof typeof severityOrder] ?? 999);
          if (sevCmp !== 0) return sevCmp;
          return (timeHorizonOrder[a.time_horizon as keyof typeof timeHorizonOrder] ?? 999) -
                 (timeHorizonOrder[b.time_horizon as keyof typeof timeHorizonOrder] ?? 999);
        });

        setAlerts(filtered);
      } catch (err: any) {
        setError(err.message);
        toast.error('Failed to load alerts');
      } finally {
        setLoading(false);
      }
    }

    loadAlerts();
  }, [selectedNetworkId, filterSeverity, filterTimeHorizon, filterStatus]);

  // Load risk signals
  useEffect(() => {
    if (!selectedNetworkId) return;

    async function loadSignals() {
      try {
        const { data, error: err } = await rpc('select', {
          schema: 'supply_chain',
          table: 'risk_signals',
          eq: {
            network_id: selectedNetworkId,
            status: 'active'
          },
          order: 'detected_at',
          order_direction: 'desc',
          limit: 50
        });

        if (err) throw err;
        setRiskSignals((data || []) as RiskSignal[]);
      } catch (err: any) {
        toast.error('Failed to load risk signals');
      }
    }

    loadSignals();
  }, [selectedNetworkId]);

  // Load forecasts
  useEffect(() => {
    if (!selectedNetworkId) return;

    async function loadForecasts() {
      try {
        const { data, error: err } = await rpc('select', {
          schema: 'supply_chain',
          table: 'market_price_forecasts',
          eq: { network_id: selectedNetworkId },
          order: 'forecast_date',
          order_direction: 'desc',
          limit: 30
        });

        if (err) throw err;
        setForecasts((data || []) as ForecastData[]);
      } catch (err: any) {
        toast.error('Failed to load forecasts');
      }
    }

    loadForecasts();
  }, [selectedNetworkId]);

  const acknowledgeAlert = useCallback(async (alertId: string) => {
    try {
      const { error: err } = await rpc('update', {
        schema: 'supply_chain',
        table: 'alert_history',
        eq: { id: alertId },
        data: { status: 'acknowledged' }
      });

      if (err) throw err;

      setAlerts(prev => prev.map(a =>
        a.id === alertId ? { ...a, status: 'acknowledged' } : a
      ));
      toast.success('Alert acknowledged');
    } catch (err: any) {
      toast.error('Failed to acknowledge alert: ' + err.message);
    }
  }, []);

  const resolveAlert = useCallback(async (alertId: string) => {
    try {
      const { error: err } = await rpc('update', {
        schema: 'supply_chain',
        table: 'alert_history',
        eq: { id: alertId },
        data: { status: 'resolved' }
      });

      if (err) throw err;

      setAlerts(prev => prev.map(a =>
        a.id === alertId ? { ...a, status: 'resolved' } : a
      ));
      toast.success('Alert resolved');
    } catch (err: any) {
      toast.error('Failed to resolve alert: ' + err.message);
    }
  }, []);

  const getSeverityColor = (severity: string): string => {
    switch(severity) {
      case 'critical': return '#d32f2f';
      case 'high': return '#f57c00';
      case 'medium': return '#fbc02d';
      case 'low': return '#388e3c';
      default: return '#666';
    }
  };

  const alertSummary = useMemo(() => {
    return {
      total: alerts.length,
      critical: alerts.filter(a => a.severity === 'critical').length,
      high: alerts.filter(a => a.severity === 'high').length,
      medium: alerts.filter(a => a.severity === 'medium').length,
      new: alerts.filter(a => a.status === 'new').length,
      acknowledged: alerts.filter(a => a.status === 'acknowledged').length,
    };
  }, [alerts]);

  const riskSignalSummary = useMemo(() => {
    return {
      total: riskSignals.length,
      bankruptcy: riskSignals.filter(s => s.risk_type === 'supplier_bankruptcy').length,
      priceSpike: riskSignals.filter(s => s.risk_type === 'price_spike').length,
      portCongestion: riskSignals.filter(s => s.risk_type === 'port_congestion').length,
      geopolitical: riskSignals.filter(s => s.risk_type === 'geopolitical_risk').length,
    };
  }, [riskSignals]);

  if (error) return <ErrorNotice title="Error" message={error} />;

  return (
    <div style={{ padding: '24px' }}>
      <div style={{ marginBottom: '24px' }}>
        <h1 style={{ marginBottom: '12px' }}>Supply Chain Risk Alerts</h1>
        <p style={{ color: '#666', marginBottom: '16px' }}>
          Early warning system for predictive supply chain intelligence
        </p>
      </div>

      {/* Network selector */}
      <div style={{ marginBottom: '24px' }}>
        <label style={{ display: 'block', marginBottom: '8px', fontWeight: '500' }}>
          Supply Chain Network
        </label>
        <select
          value={selectedNetworkId || ''}
          onChange={(e) => setSelectedNetworkId(e.target.value)}
          style={{
            padding: '8px 12px',
            borderRadius: '4px',
            border: '1px solid #ccc',
            fontSize: '14px',
            minWidth: '300px'
          }}
        >
          {networks.map(net => (
            <option key={net.id} value={net.id}>
              {net.name} ({net.product_category})
            </option>
          ))}
        </select>
      </div>

      {/* KPI Cards */}
      <div style={{
        display: 'grid',
        gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))',
        gap: '16px',
        marginBottom: '24px'
      }}>
        <div style={{
          padding: '16px',
          background: '#f5f5f5',
          borderRadius: '8px',
          borderLeft: `4px solid ${getSeverityColor('critical')}`
        }}>
          <div style={{ color: '#666', fontSize: '12px', marginBottom: '4px' }}>CRITICAL ALERTS</div>
          <div style={{ fontSize: '28px', fontWeight: 'bold', color: getSeverityColor('critical') }}>
            {alertSummary.critical}
          </div>
        </div>

        <div style={{
          padding: '16px',
          background: '#f5f5f5',
          borderRadius: '8px',
          borderLeft: `4px solid ${getSeverityColor('high')}`
        }}>
          <div style={{ color: '#666', fontSize: '12px', marginBottom: '4px' }}>HIGH ALERTS</div>
          <div style={{ fontSize: '28px', fontWeight: 'bold', color: getSeverityColor('high') }}>
            {alertSummary.high}
          </div>
        </div>

        <div style={{
          padding: '16px',
          background: '#f5f5f5',
          borderRadius: '8px',
          borderLeft: `4px solid #2196f3`
        }}>
          <div style={{ color: '#666', fontSize: '12px', marginBottom: '4px' }}>NEW ALERTS</div>
          <div style={{ fontSize: '28px', fontWeight: 'bold', color: '#2196f3' }}>
            {alertSummary.new}
          </div>
        </div>

        <div style={{
          padding: '16px',
          background: '#f5f5f5',
          borderRadius: '8px',
          borderLeft: `4px solid #4caf50`
        }}>
          <div style={{ color: '#666', fontSize: '12px', marginBottom: '4px' }}>RISK SIGNALS</div>
          <div style={{ fontSize: '28px', fontWeight: 'bold', color: '#4caf50' }}>
            {riskSignalSummary.total}
          </div>
        </div>
      </div>

      {/* Tab navigation */}
      <div style={{
        display: 'flex',
        gap: '0',
        marginBottom: '24px',
        borderBottom: '1px solid #ccc'
      }}>
        {(['alerts', 'signals', 'forecasts'] as const).map(tab => (
          <button
            key={tab}
            onClick={() => setActiveTab(tab)}
            style={{
              padding: '12px 20px',
              background: activeTab === tab ? '#2196f3' : 'transparent',
              color: activeTab === tab ? 'white' : '#666',
              border: 'none',
              borderBottom: activeTab === tab ? '3px solid #1976d2' : 'none',
              cursor: 'pointer',
              fontSize: '14px',
              fontWeight: activeTab === tab ? 'bold' : 'normal',
              textTransform: 'capitalize'
            }}
          >
            {tab}
          </button>
        ))}
      </div>

      {/* Alerts Tab */}
      {activeTab === 'alerts' && (
        <div>
          <div style={{
            display: 'flex',
            gap: '12px',
            marginBottom: '16px',
            flexWrap: 'wrap'
          }}>
            <div>
              <label style={{ fontSize: '12px', color: '#666' }}>Severity:</label>
              <select
                value={filterSeverity || ''}
                onChange={(e) => setFilterSeverity(e.target.value || null)}
                style={{
                  padding: '6px 12px',
                  borderRadius: '4px',
                  border: '1px solid #ccc',
                  fontSize: '12px'
                }}
              >
                <option value="">All</option>
                <option value="critical">Critical</option>
                <option value="high">High</option>
                <option value="medium">Medium</option>
                <option value="low">Low</option>
              </select>
            </div>

            <div>
              <label style={{ fontSize: '12px', color: '#666' }}>Time Horizon:</label>
              <select
                value={filterTimeHorizon || ''}
                onChange={(e) => setFilterTimeHorizon(e.target.value || null)}
                style={{
                  padding: '6px 12px',
                  borderRadius: '4px',
                  border: '1px solid #ccc',
                  fontSize: '12px'
                }}
              >
                <option value="">All</option>
                <option value="30d">30 Days</option>
                <option value="60d">60 Days</option>
                <option value="90d">90 Days</option>
              </select>
            </div>

            <div>
              <label style={{ fontSize: '12px', color: '#666' }}>Status:</label>
              <select
                value={filterStatus || ''}
                onChange={(e) => setFilterStatus(e.target.value || null)}
                style={{
                  padding: '6px 12px',
                  borderRadius: '4px',
                  border: '1px solid #ccc',
                  fontSize: '12px'
                }}
              >
                <option value="">All</option>
                <option value="new">New</option>
                <option value="acknowledged">Acknowledged</option>
                <option value="resolved">Resolved</option>
              </select>
            </div>
          </div>

          {loading ? (
            <div style={{ padding: '24px', textAlign: 'center', color: '#999' }}>
              Loading alerts...
            </div>
          ) : alerts.length === 0 ? (
            <div style={{ padding: '24px', textAlign: 'center', color: '#999' }}>
              No alerts found
            </div>
          ) : (
            <div style={{ display: 'flex', flexDirection: 'column', gap: '12px' }}>
              {alerts.map(alert => (
                <div
                  key={alert.id}
                  style={{
                    padding: '16px',
                    background: 'white',
                    border: `2px solid ${getSeverityColor(alert.severity)}`,
                    borderRadius: '8px',
                    display: 'flex',
                    justifyContent: 'space-between',
                    alignItems: 'flex-start',
                    gap: '16px'
                  }}
                >
                  <div style={{ flex: 1 }}>
                    <div style={{
                      display: 'flex',
                      alignItems: 'center',
                      gap: '12px',
                      marginBottom: '8px'
                    }}>
                      <span style={{
                        padding: '4px 8px',
                        background: getSeverityColor(alert.severity),
                        color: 'white',
                        borderRadius: '4px',
                        fontSize: '11px',
                        fontWeight: 'bold',
                        textTransform: 'uppercase'
                      }}>
                        {alert.severity}
                      </span>
                      <span style={{
                        padding: '4px 8px',
                        background: '#e3f2fd',
                        color: '#1976d2',
                        borderRadius: '4px',
                        fontSize: '11px'
                      }}>
                        {alert.time_horizon}
                      </span>
                      <span style={{
                        padding: '4px 8px',
                        background: alert.status === 'new' ? '#fff3cd' : alert.status === 'acknowledged' ? '#d1ecf1' : '#d4edda',
                        color: alert.status === 'new' ? '#856404' : alert.status === 'acknowledged' ? '#0c5460' : '#155724',
                        borderRadius: '4px',
                        fontSize: '11px',
                        textTransform: 'capitalize'
                      }}>
                        {alert.status}
                      </span>
                    </div>

                    <h4 style={{ marginBottom: '8px', color: '#333' }}>
                      {alert.alert_message}
                    </h4>

                    {alert.recommendation && (
                      <p style={{ color: '#666', fontSize: '13px', marginBottom: '8px' }}>
                        <strong>Recommendation:</strong> {alert.recommendation}
                      </p>
                    )}

                    {alert.estimated_impact_value && (
                      <p style={{ color: '#666', fontSize: '13px' }}>
                        <strong>Estimated Impact:</strong> ${alert.estimated_impact_value.toLocaleString()}
                      </p>
                    )}

                    <p style={{ color: '#999', fontSize: '12px', marginTop: '8px' }}>
                      {new Date(alert.created_at).toLocaleString()}
                    </p>
                  </div>

                  <div style={{ display: 'flex', gap: '8px', flexDirection: 'column' }}>
                    {alert.status === 'new' && (
                      <button
                        onClick={() => acknowledgeAlert(alert.id)}
                        style={{
                          padding: '8px 16px',
                          background: '#2196f3',
                          color: 'white',
                          border: 'none',
                          borderRadius: '4px',
                          cursor: 'pointer',
                          fontSize: '12px'
                        }}
                      >
                        Acknowledge
                      </button>
                    )}
                    {alert.status !== 'resolved' && (
                      <button
                        onClick={() => resolveAlert(alert.id)}
                        style={{
                          padding: '8px 16px',
                          background: '#4caf50',
                          color: 'white',
                          border: 'none',
                          borderRadius: '4px',
                          cursor: 'pointer',
                          fontSize: '12px'
                        }}
                      >
                        Resolve
                      </button>
                    )}
                  </div>
                </div>
              ))}
            </div>
          )}
        </div>
      )}

      {/* Risk Signals Tab */}
      {activeTab === 'signals' && (
        <div>
          <div style={{ marginBottom: '16px' }}>
            <h3>Active Risk Signals ({riskSignalSummary.total})</h3>
            <p style={{ color: '#666', fontSize: '13px' }}>
              Supplier Bankruptcy: {riskSignalSummary.bankruptcy} |
              Price Spikes: {riskSignalSummary.priceSpike} |
              Port Congestion: {riskSignalSummary.portCongestion} |
              Geopolitical: {riskSignalSummary.geopolitical}
            </p>
          </div>

          {riskSignals.length === 0 ? (
            <div style={{ padding: '24px', textAlign: 'center', color: '#999' }}>
              No active risk signals
            </div>
          ) : (
            <div style={{ display: 'flex', flexDirection: 'column', gap: '12px' }}>
              {riskSignals.map(signal => (
                <div
                  key={signal.id}
                  style={{
                    padding: '16px',
                    background: 'white',
                    border: `2px solid ${getSeverityColor(signal.severity)}`,
                    borderRadius: '8px'
                  }}
                >
                  <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'start', marginBottom: '8px' }}>
                    <div>
                      <span style={{
                        padding: '4px 8px',
                        background: getSeverityColor(signal.severity),
                        color: 'white',
                        borderRadius: '4px',
                        fontSize: '11px',
                        fontWeight: 'bold',
                        textTransform: 'uppercase',
                        marginRight: '8px'
                      }}>
                        {signal.severity}
                      </span>
                      <span style={{
                        padding: '4px 8px',
                        background: '#f5f5f5',
                        borderRadius: '4px',
                        fontSize: '11px',
                        textTransform: 'uppercase'
                      }}>
                        {signal.risk_type.replace(/_/g, ' ')}
                      </span>
                    </div>
                    <span style={{ fontSize: '12px', color: '#999' }}>
                      Confidence: {(signal.confidence_score * 100).toFixed(0)}%
                    </span>
                  </div>

                  <p style={{ margin: '12px 0', color: '#333' }}>
                    <strong>Probability:</strong> {signal.probability_percent}%
                  </p>

                  {signal.mitigation_plan && (
                    <p style={{ color: '#666', fontSize: '13px' }}>
                      <strong>Mitigation:</strong> {signal.mitigation_plan}
                    </p>
                  )}

                  <p style={{ color: '#999', fontSize: '12px', marginTop: '8px' }}>
                    Detected: {new Date(signal.detected_at).toLocaleString()}
                  </p>
                </div>
              ))}
            </div>
          )}
        </div>
      )}

      {/* Forecasts Tab */}
      {activeTab === 'forecasts' && (
        <div>
          <h3>Market Price Forecasts</h3>

          {forecasts.length === 0 ? (
            <div style={{ padding: '24px', textAlign: 'center', color: '#999' }}>
              No forecasts available
            </div>
          ) : (
            <div style={{ overflowX: 'auto' }}>
              <table style={{ width: '100%', borderCollapse: 'collapse' }}>
                <thead>
                  <tr style={{ background: '#f5f5f5', borderBottom: '2px solid #ccc' }}>
                    <th style={{ padding: '12px', textAlign: 'left', fontWeight: 'bold' }}>Product</th>
                    <th style={{ padding: '12px', textAlign: 'right', fontWeight: 'bold' }}>Current</th>
                    <th style={{ padding: '12px', textAlign: 'right', fontWeight: 'bold' }}>30d</th>
                    <th style={{ padding: '12px', textAlign: 'right', fontWeight: 'bold' }}>60d</th>
                    <th style={{ padding: '12px', textAlign: 'right', fontWeight: 'bold' }}>90d</th>
                    <th style={{ padding: '12px', textAlign: 'center', fontWeight: 'bold' }}>Confidence</th>
                  </tr>
                </thead>
                <tbody>
                  {forecasts.map(forecast => (
                    <tr key={forecast.product_category} style={{ borderBottom: '1px solid #eee' }}>
                      <td style={{ padding: '12px' }}>{forecast.product_category}</td>
                      <td style={{ padding: '12px', textAlign: 'right' }}>
                        ${forecast.current_price.toFixed(2)}
                      </td>
                      <td style={{
                        padding: '12px',
                        textAlign: 'right',
                        color: forecast.predicted_change_30d && forecast.predicted_change_30d > 0 ? '#d32f2f' : '#388e3c'
                      }}>
                        {forecast.forecast_30d_price ? (
                          <>
                            ${forecast.forecast_30d_price.toFixed(2)}
                            {forecast.predicted_change_30d && (
                              <span style={{ fontSize: '12px' }}>
                                {' '}({forecast.predicted_change_30d > 0 ? '+' : ''}{forecast.predicted_change_30d.toFixed(1)}%)
                              </span>
                            )}
                          </>
                        ) : 'N/A'}
                      </td>
                      <td style={{
                        padding: '12px',
                        textAlign: 'right',
                        color: forecast.predicted_change_60d && forecast.predicted_change_60d > 0 ? '#d32f2f' : '#388e3c'
                      }}>
                        {forecast.forecast_60d_price ? (
                          <>
                            ${forecast.forecast_60d_price.toFixed(2)}
                            {forecast.predicted_change_60d && (
                              <span style={{ fontSize: '12px' }}>
                                {' '}({forecast.predicted_change_60d > 0 ? '+' : ''}{forecast.predicted_change_60d.toFixed(1)}%)
                              </span>
                            )}
                          </>
                        ) : 'N/A'}
                      </td>
                      <td style={{
                        padding: '12px',
                        textAlign: 'right',
                        color: forecast.predicted_change_90d && forecast.predicted_change_90d > 0 ? '#d32f2f' : '#388e3c'
                      }}>
                        {forecast.forecast_90d_price ? (
                          <>
                            ${forecast.forecast_90d_price.toFixed(2)}
                            {forecast.predicted_change_90d && (
                              <span style={{ fontSize: '12px' }}>
                                {' '}({forecast.predicted_change_90d > 0 ? '+' : ''}{forecast.predicted_change_90d.toFixed(1)}%)
                              </span>
                            )}
                          </>
                        ) : 'N/A'}
                      </td>
                      <td style={{ padding: '12px', textAlign: 'center' }}>
                        {(forecast.confidence_score * 100).toFixed(0)}%
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}
    </div>
  );
}
