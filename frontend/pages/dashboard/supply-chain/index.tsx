import { useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import PageHead from '@/components/PageHead';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { money } from '@/lib/api';

export default function SupplyChainOS() {
  const { tenant, loading: shellLoading } = useAccount();
  const [metrics, setMetrics] = useState<any>(null);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    if (!tenant) return;
    rpc('supply_chain.get_overview_metrics', { p_tenant: tenant }).then(r => {
      setMetrics(r[0] || { cost_saved_month: 0, disruptions_avoided: 0, cash_freed_up: 0, active_auctions: 0, pending_financing: 0, compliance_items: 0 });
      setLoading(false);
    }).catch(e => setLoading(false));
  }, [tenant]);

  if (shellLoading || !tenant) return <AppShell loading />;
  return <AppShell><PageHead title="Supply Chain OS" subtitle="Real-time orchestration for 189 countries, 1,350 trades" />{!loading && metrics && <div style={{display:'grid', gridTemplateColumns:'repeat(4,1fr)', gap:'1rem', margin:'2rem 0'}}><Metric label="Cost Saved" value={money(metrics.cost_saved_month)} color="#10b981"/><Metric label="Disruptions Avoided" value={metrics.disruptions_avoided} color="#3b82f6"/><Metric label="Cash Freed" value={money(metrics.cash_freed_up)} color="#8b5cf6"/><Metric label="Active Auctions" value={metrics.active_auctions} color="#f59e0b"/></div>}<div style={{display:'grid', gridTemplateColumns:'repeat(2,1fr)', gap:'1.5rem'}}><LayerLink title="⚡ Supply Mesh" desc="Real-time auctions" link="/dashboard/supply-chain/mesh"/><LayerLink title="🎯 Disruption Engine" desc="60-day early warnings" link="/dashboard/supply-chain/forecast"/><LayerLink title="💰 Supply Chain Capital" desc="Working capital financing" link="/dashboard/supply-chain/financing"/><LayerLink title="✓ Industry Compliance" desc="1,350 trade templates" link="/dashboard/supply-chain/compliance"/></div></AppShell>;
}

function Metric({label, value, color}: any) {
  return <div style={{padding:'1rem', background:'white', border:'1px solid #e5e7eb', borderLeft:4px solid , borderRadius:'0.5rem'}}><div style={{fontSize:'0.875rem', color:'#6b7280'}}>{label}</div><div style={{fontSize:'1.75rem', fontWeight:'bold', marginTop:'0.5rem'}}>{value}</div></div>;
}

function LayerLink({title, desc, link}: any) {
  return <Link href={link}><a style={{display:'block', padding:'1.5rem', background:'white', border:'1px solid #e5e7eb', borderRadius:'0.75rem', textDecoration:'none', color:'inherit'}}><div style={{fontWeight:'600', marginBottom:'0.5rem'}}>{title}</div><div style={{fontSize:'0.875rem', color:'#6b7280'}}>{desc}</div></a></Link>;
}
