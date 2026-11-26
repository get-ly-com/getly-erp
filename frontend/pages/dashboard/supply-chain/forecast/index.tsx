import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import PageHead from '@/components/PageHead';
import Skeleton from '@/components/Skeleton';
import { rpc } from '@/lib/db';

export default function DisruptionEngine() {
  const { tenant } = useAccount();
  const [alerts, setAlerts] = useState<any[]>([]);
  const [forecast, setForecast] = useState<any>(null);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    if (!tenant) return;
    Promise.all([
      rpc('disruption.get_active_alerts', { p_tenant: tenant }),
      rpc('disruption.get_demand_forecast', { p_tenant: tenant })
    ]).then(([a, f]) => {
      setAlerts(a || []);
      setForecast(f || []);
      setLoading(false);
    });
  }, [tenant]);

  if (loading) return <AppShell><Skeleton/></AppShell>;

  return <AppShell>
    <PageHead title="Disruption Engine" subtitle="60-day early warnings & predictive rerouting" />
    
    <div style={{marginBottom:'2rem'}}>
      <h2 style={{fontSize:'1.25rem', fontWeight:'bold', marginBottom:'1rem'}}>⚠️ Active Disruption Alerts ({alerts.length})</h2>
      <div style={{display:'grid', gap:'1rem', gridTemplateColumns:'repeat(auto-fit, minmax(300px, 1fr))'}}>
        {alerts.map((a, i) => <AlertCard key={i} alert={a}/>)}
      </div>
    </div>

    <div>
      <h2 style={{fontSize:'1.25rem', fontWeight:'bold', marginBottom:'1rem'}}>📈 Demand Forecast</h2>
      <div style={{background:'white', border:'1px solid #e5e7eb', borderRadius:'0.75rem', padding:'1.5rem'}}>
        <div style={{display:'grid', gridTemplateColumns:'repeat(auto-fit, minmax(150px, 1fr))', gap:'1rem'}}>
          {forecast.map && forecast.map((f: any, i: number) => <div key={i} style={{textAlign:'center', padding:'1rem', background:'#f9fafb', borderRadius:'0.5rem'}}>
            <div style={{fontSize:'0.875rem', color:'#6b7280', marginBottom:'0.5rem'}}>{f.month || f.period}</div>
            <div style={{fontSize:'1.75rem', fontWeight:'bold'}}>{f.forecast_units}K</div>
            <div style={{fontSize:'0.75rem', color:'#6b7280', marginTop:'0.5rem'}}>Accuracy: {f.accuracy}%</div>
          </div>)}
        </div>
      </div>
    </div>
  </AppShell>;
}

function AlertCard({alert}: any) {
  const getSeverityColor = (severity: string) => {
    switch(severity) {
      case 'critical': return '#ef4444';
      case 'high': return '#f59e0b';
      case 'medium': return '#eab308';
      default: return '#3b82f6';
    }
  };

  return <div style={{padding:'1.5rem', background:'white', border:2px solid , borderRadius:'0.75rem'}}>
    <div style={{display:'flex', justifyContent:'space-between', alignItems:'start', marginBottom:'1rem'}}>
      <h3 style={{fontWeight:'bold', fontSize:'1rem'}}>{alert.type}</h3>
      <span style={{background:getSeverityColor(alert.severity)+'30', color:getSeverityColor(alert.severity), padding:'0.25rem 0.75rem', borderRadius:'0.25rem', fontSize:'0.75rem', fontWeight:'600', textTransform:'uppercase'}}>{alert.severity}</span>
    </div>
    <p style={{fontSize:'0.875rem', color:'#4b5563', marginBottom:'1rem'}}>{alert.description}</p>
    <div style={{fontSize:'0.75rem', color:'#6b7280', marginBottom:'1rem'}}><strong>Impact:</strong> {alert.affected_suppliers} suppliers, {alert.affected_routes} routes</div>
    <div style={{display:'flex', gap:'0.5rem'}}>
      <button style={{flex:1, padding:'0.5rem', background:'#3b82f6', color:'white', border:'none', borderRadius:'0.375rem', cursor:'pointer', fontSize:'0.875rem', fontWeight:'600'}}>Auto-Reroute</button>
      <button style={{flex:1, padding:'0.5rem', background:'#f3f4f6', border:'1px solid #d1d5db', borderRadius:'0.375rem', cursor:'pointer', fontSize:'0.875rem', fontWeight:'600'}}>Details</button>
    </div>
  </div>;
}
