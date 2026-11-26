import { useCallback, useEffect, useMemo, useState } from 'react';
import { useRouter } from 'next/router';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { rpc, rows } from '@/lib/db';
import { toast } from '@/components/Toast';
import s from '@/styles/dashboards.module.css';
import ReactFlow, {
  Node,
  Edge,
  Controls,
  Background,
  useNodesState,
  useEdgesState,
  Position,
  Handle
} from 'reactflow';
import 'reactflow/dist/style.css';

type Network = {
  id: string;
  buyer_id: string;
  name: string;
  product_category: string;
  status: string;
  tier_depth: number;
  total_supplier_count: number;
};

type SupplierNode = {
  id: string;
  supplier_id: string;
  tier_level: number;
  quality_score: number;
  reliability_score: number;
  capacity_units: number;
  lead_time_days: number;
  country_code: string;
  status: string;
};

type SupplierEdge = {
  id: string;
  buyer_node_id: string;
  supplier_node_id: string;
  relationship_type: string;
  dependency_critical: boolean;
  volume_units: number;
  price_per_unit: number;
  status: string;
};

const SupplierNodeComponent = ({ data }: { data: any }) => {
  return (
    <div style={{
      padding: '12px 8px',
      background: data.tier === 1 ? '#e3f2fd' : data.tier === 2 ? '#f3e5f5' : '#fff3e0',
      border: `2px solid ${data.critical ? '#d32f2f' : '#90caf9'}`,
      borderRadius: '6px',
      minWidth: '140px',
      textAlign: 'center',
      fontSize: '12px',
      fontWeight: data.critical ? 'bold' : 'normal'
    }}>
      <Handle type="target" position={Position.Top} />
      <div style={{ fontWeight: 'bold', marginBottom: '4px' }}>{data.label}</div>
      <div>Tier {data.tier}</div>
      <div>Quality: {data.quality}%</div>
      <div>Lead: {data.lead_time}d</div>
      {data.critical && <div style={{ color: '#d32f2f' }}>⚠️ Critical</div>}
      <Handle type="source" position={Position.Bottom} />
    </div>
  );
};

export default function SupplyChainOverview() {
  return <AppShell><SupplyChainOverviewApp /></AppShell>;
}

function SupplyChainOverviewApp() {
  const router = useRouter();
  const [networks, setNetworks] = useState<Network[]>([]);
  const [selectedNetwork, setSelectedNetwork] = useState<Network | null>(null);
  const [nodes, setNodes, onNodesChange] = useNodesState<Node>([]);
  const [edges, setEdges, onEdgesChange] = useEdgesState<Edge>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [supplyChainData, setSupplyChainData] = useState<{ nodes: SupplierNode[]; edges: SupplierEdge[] } | null>(null);

  // Fetch user's supply chain networks
  useEffect(() => {
    async function loadNetworks() {
      try {
        setLoading(true);
        const data = await rows<Network>('supply_chain', 'networks', (q) =>
          q.eq('status', 'active')
        );

        setNetworks(data || []);

        if (data && data.length > 0) {
          setSelectedNetwork(data[0]);
        }
      } catch (err) {
        const message = err instanceof Error ? err.message : 'Failed to load supply chains';
        setError(message);
        toast({ type: 'error', message });
      } finally {
        setLoading(false);
      }
    }

    loadNetworks();
  }, []);

  // Fetch graph data when network is selected
  useEffect(() => {
    async function loadGraphData() {
      if (!selectedNetwork) return;

      try {
        const graphData = await rpc('supply_chain', 'get_supply_chain_graph', {
          p_network_id: selectedNetwork.id,
          p_depth: selectedNetwork.tier_depth || 3
        });

        const graphResult = Array.isArray(graphData) ? graphData[0] : graphData;
        if (graphResult) {
          setSupplyChainData({
            nodes: graphResult.nodes || [],
            edges: graphResult.edges || []
          });
        }
      } catch (err) {
        const message = err instanceof Error ? err.message : 'Failed to load graph';
        setError(message);
        toast({ type: 'error', message });
      }
    }

    loadGraphData();
  }, [selectedNetwork]);

  // Transform supply chain data to React Flow nodes and edges
  useMemo(() => {
    if (!supplyChainData) return;

    const rfNodes: Node[] = supplyChainData.nodes.map((node: SupplierNode, index: number) => ({
      id: node.id,
      data: {
        label: `Supplier ${index + 1}`,
        tier: node.tier_level,
        quality: Math.round(node.quality_score),
        lead_time: node.lead_time_days,
        critical: false
      },
      position: {
        x: (node.tier_level - 1) * 300,
        y: index * 120
      },
      type: 'default'
    }));

    const rfEdges: Edge[] = supplyChainData.edges.map((edge: SupplierEdge) => ({
      id: edge.id,
      source: edge.buyer_node_id,
      target: edge.supplier_node_id,
      animated: edge.dependency_critical,
      style: {
        stroke: edge.dependency_critical ? '#d32f2f' : '#90caf9',
        strokeWidth: edge.dependency_critical ? 3 : 2
      }
    }));

    setNodes(rfNodes);
    setEdges(rfEdges);
  }, [supplyChainData, setNodes, setEdges]);

  if (loading) {
    return (
      <div className={s.page}>
        <h1>Supply Chain Overview</h1>
        <div style={{ padding: '20px', textAlign: 'center' }}>Loading...</div>
      </div>
    );
  }

  if (error) {
    return (
      <div className={s.page}>
        <h1>Supply Chain Overview</h1>
        <ErrorNotice error={error} />
      </div>
    );
  }

  return (
    <div className={s.page}>
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '20px' }}>
        <h1>Supply Chain Overview</h1>
        <button
          onClick={() => router.push('/dashboard/supply-chain/request-new')}
          style={{
            padding: '8px 16px',
            background: '#1976d2',
            color: 'white',
            border: 'none',
            borderRadius: '4px',
            cursor: 'pointer'
          }}
        >
          + New Supply Chain
        </button>
      </div>

      {networks.length === 0 ? (
        <div style={{ padding: '40px', textAlign: 'center', background: '#f5f5f5', borderRadius: '4px' }}>
          <p>No supply chains created yet.</p>
          <button
            onClick={() => router.push('/dashboard/supply-chain/request-new')}
            style={{
              marginTop: '16px',
              padding: '12px 24px',
              background: '#1976d2',
              color: 'white',
              border: 'none',
              borderRadius: '4px',
              cursor: 'pointer',
              fontSize: '16px'
            }}
          >
            Create Your First Supply Chain
          </button>
        </div>
      ) : (
        <>
          <div style={{ marginBottom: '16px' }}>
            <label style={{ marginRight: '8px' }}>Select Network:</label>
            <select
              value={selectedNetwork?.id || ''}
              onChange={(e) => {
                const net = networks.find(n => n.id === e.target.value);
                setSelectedNetwork(net || null);
              }}
              style={{
                padding: '8px',
                borderRadius: '4px',
                border: '1px solid #ccc'
              }}
            >
              {networks.map(net => (
                <option key={net.id} value={net.id}>
                  {net.name} - {net.product_category}
                </option>
              ))}
            </select>
          </div>

          {selectedNetwork && (
            <div style={{ marginBottom: '16px', padding: '12px', background: '#f5f5f5', borderRadius: '4px' }}>
              <h3>{selectedNetwork.name}</h3>
              <p>Category: {selectedNetwork.product_category}</p>
              <p>Suppliers: {selectedNetwork.total_supplier_count}</p>
              <p>Max Tier Depth: {selectedNetwork.tier_depth}</p>
            </div>
          )}

          <div style={{
            width: '100%',
            height: '600px',
            border: '1px solid #ddd',
            borderRadius: '4px',
            overflow: 'hidden'
          }}>
            <ReactFlow nodes={nodes} edges={edges} onNodesChange={onNodesChange} onEdgesChange={onEdgesChange}>
              <Background />
              <Controls />
            </ReactFlow>
          </div>

          {supplyChainData && supplyChainData.nodes.length > 0 && (
            <div style={{ marginTop: '20px' }}>
              <h3>Network Summary</h3>
              <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr 1fr', gap: '16px' }}>
                <div style={{ padding: '12px', background: '#f5f5f5', borderRadius: '4px' }}>
                  <div style={{ fontSize: '12px', color: '#666' }}>Total Nodes</div>
                  <div style={{ fontSize: '24px', fontWeight: 'bold' }}>{supplyChainData.nodes.length}</div>
                </div>
                <div style={{ padding: '12px', background: '#f5f5f5', borderRadius: '4px' }}>
                  <div style={{ fontSize: '12px', color: '#666' }}>Total Relationships</div>
                  <div style={{ fontSize: '24px', fontWeight: 'bold' }}>{supplyChainData.edges.length}</div>
                </div>
                <div style={{ padding: '12px', background: '#f5f5f5', borderRadius: '4px' }}>
                  <div style={{ fontSize: '12px', color: '#666' }}>Critical Dependencies</div>
                  <div style={{ fontSize: '24px', fontWeight: 'bold' }}>
                    {supplyChainData.edges.filter((e: SupplierEdge) => e.dependency_critical).length}
                  </div>
                </div>
              </div>
            </div>
          )}
        </>
      )}
    </div>
  );
}
