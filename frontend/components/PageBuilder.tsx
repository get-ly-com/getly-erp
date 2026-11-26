'use client';

import React, { useState, useCallback, useMemo } from 'react';
import ReactFlow, {
  Node,
  Edge,
  Background,
  Controls,
  addEdge,
  useNodesState,
  useEdgesState,
  Connection,
} from 'reactflow';
import 'reactflow/dist/style.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export interface PageSection {
  id: string;
  type: 'hero' | 'features' | 'testimonials' | 'cta' | 'form' | 'gallery' | 'text' | 'divider';
  title: string;
  content: string;
  settings?: Record<string, any>;
}

interface PageBuilderProps {
  sections?: PageSection[];
  onChange?: (sections: PageSection[]) => void;
  editable?: boolean;
}

// Short text marks instead of emoji, so they read the same on every platform and to screen readers.
const SECTION_TYPES = [
  { id: 'hero', label: 'Hero', icon: 'H' },
  { id: 'features', label: 'Features', icon: 'F' },
  { id: 'testimonials', label: 'Testimonials', icon: 'Q' },
  { id: 'cta', label: 'Call to action', icon: 'C' },
  { id: 'form', label: 'Form', icon: 'Fm' },
  { id: 'gallery', label: 'Gallery', icon: 'G' },
  { id: 'text', label: 'Text', icon: 'T' },
  { id: 'divider', label: 'Divider', icon: '—' },
];

const SectionNode = ({ data }: any) => {
  const [isEditing, setIsEditing] = useState(false);
  const [title, setTitle] = useState(data.title);

  return (
    <div className="page-builder-node">
      <div className="node-header">
        <span className="node-icon" aria-hidden="true">{data.icon}</span>
        <span className="node-label">{data.label}</span>
      </div>
      {isEditing ? (
        <input
          className="node-input"
          value={title}
          onChange={(e) => setTitle(e.target.value)}
          onBlur={() => {
            setIsEditing(false);
            data.onUpdate?.(data.id, { title });
          }}
          onKeyDown={(e) => { if (e.key === 'Enter' || e.key === 'Escape') (e.target as HTMLInputElement).blur(); }}
          aria-label={`${data.label} section title`}
          autoFocus
        />
      ) : (
        <button
          type="button"
          className="node-title"
          onDoubleClick={() => setIsEditing(true)}
          onClick={() => setIsEditing(true)}
          aria-label={`Rename ${data.label} section: ${title}`}
        >
          {title}
        </button>
      )}
      <div className="node-handle" aria-hidden="true">Drag to move</div>
    </div>
  );
};

const nodeTypes = {
  section: SectionNode,
};

export const PageBuilder: React.FC<PageBuilderProps> = ({
  sections = [],
  onChange,
  editable = true,
}) => {
  const initialNodes = useMemo(
    () =>
      sections.map((section, index) => ({
        id: section.id,
        data: {
          label: section.type,
          icon: SECTION_TYPES.find(t => t.id === section.type)?.icon || '•',
          title: section.title,
        },
        position: { x: 0, y: index * 150 },
        type: 'section',
      })),
    [sections]
  );

  const [nodes, setNodes, onNodesChange] = useNodesState(initialNodes);
  const [edges, setEdges, onEdgesChange] = useEdgesState([]);

  const onConnect = useCallback(
    (connection: Connection) => setEdges((eds) => addEdge(connection, eds)),
    [setEdges]
  );

  const handleSectionUpdate = useCallback(
    (id: string, updates: Partial<PageSection>) => {
      setNodes((nds) =>
        nds.map((node) => {
          if (node.id === id) {
            return {
              ...node,
              data: { ...node.data, ...updates },
            };
          }
          return node;
        })
      );
    },
    [setNodes]
  );

  const handleAddSection = useCallback(
    (type: string) => {
      const newId = `section-${Date.now()}`;
      const sectionType = SECTION_TYPES.find(t => t.id === type);

      const newNode: Node = {
        id: newId,
        data: {
          label: type,
          icon: sectionType?.icon || '•',
          title: sectionType?.label || 'New Section',
        },
        position: {
          x: 0,
          y: nodes.length * 150,
        },
        type: 'section',
      };

      setNodes((nds) => [...nds, newNode]);
    },
    [nodes.length, setNodes]
  );

  const handleRemoveSection = useCallback(
    (id: string) => {
      setNodes((nds) => nds.filter((n) => n.id !== id));
      setEdges((eds) => eds.filter((e) => e.source !== id && e.target !== id));
    },
    [setNodes, setEdges]
  );

  const [said, setSaid] = useState('');
  const add = (type: string) => { handleAddSection(type); setSaid(`${SECTION_TYPES.find((t) => t.id === type)?.label || 'Section'} added`); };
  const remove = async (id: string, label: string) => {
    if (!(await confirmDialog(`Remove the ${label} section?`))) return;
    handleRemoveSection(id); setSaid(`${label} removed`);
  };
  const hasForm = nodes.some((n) => n.data?.label === 'form');

  return (
    <div className="page-builder">
      <div className="builder-toolbar">
        <h3 id="pb-add">Add sections</h3>
        <div className="section-palette" role="group" aria-labelledby="pb-add">
          {SECTION_TYPES.map((sectionType) => (
            <button
              key={sectionType.id}
              type="button"
              className="palette-button"
              onClick={() => add(sectionType.id)}
              disabled={!editable}
            >
              <span className="button-icon" aria-hidden="true">{sectionType.icon}</span>
              <span className="button-label">{sectionType.label}</span>
            </button>
          ))}
        </div>
        {nodes.length > 0 && !hasForm && (
          <p className="builder-note" role="note"><strong>Needs attention:</strong> no Form section yet, so visitors can’t sign up.</p>
        )}
        <h3 id="pb-list" style={{ marginTop: '1rem' }}>On this page ({nodes.length})</h3>
        {nodes.length === 0 ? <p className="builder-empty">Nothing yet. Add a Hero to start.</p> : (
          <ol className="section-list" aria-labelledby="pb-list">
            {nodes.map((n) => (
              <li key={n.id}>
                <span>{String(n.data?.title || n.data?.label)}</span>
                {editable && <button type="button" className="list-remove" onClick={() => remove(n.id, String(n.data?.title || n.data?.label))} aria-label={`Remove ${String(n.data?.title || n.data?.label)}`}>Remove</button>}
              </li>
            ))}
          </ol>
        )}
        <p className="sr-only" role="status" aria-live="polite">{said}</p>
      </div>

      <div className="builder-canvas" role="region" aria-label="Page layout canvas. The list on the left has the same sections.">
        <ReactFlow
          nodes={nodes}
          edges={edges}
          onNodesChange={onNodesChange}
          onEdgesChange={onEdgesChange}
          onConnect={onConnect}
          nodeTypes={nodeTypes}
          fitView
        >
          <Background />
          <Controls />
        </ReactFlow>
      </div>

      <style jsx>{`
        .page-builder {
          display: flex;
          height: 600px;
          gap: 1rem;
          background: var(--sunken);
          border-radius: 8px;
          overflow: hidden;
        }

        .builder-toolbar {
          width: 200px;
          background: var(--surface);
          border-right: 1px solid var(--border);
          padding: 1rem;
          overflow-y: auto;
        }

        .builder-toolbar h3 {
          margin: 0 0 1rem 0;
          font-size: 0.875rem;
          font-weight: 600;
          color: var(--text);
        }

        .section-palette {
          display: flex;
          flex-direction: column;
          gap: 0.5rem;
        }

        .palette-button {
          display: flex;
          align-items: center;
          gap: 0.5rem;
          padding: 0.75rem;
          background: var(--surface-2);
          border: 1px solid var(--border);
          color: var(--text);
          min-height: 44px;
          border-radius: 4px;
          cursor: pointer;
          transition: all 0.2s;
          font-size: 0.875rem;
        }

        .palette-button:hover {
          background: var(--hover);
          border-color: var(--border-strong);
        }

        .button-icon {
          font-size: 1.2rem;
        }

        .button-label {
          flex: 1;
          text-align: left;
        }

        .builder-canvas {
          flex: 1;
          min-height: 360px;
          background: var(--surface);
          border-radius: 0 8px 8px 0;
        }

        .palette-button:focus-visible, .list-remove:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
        .palette-button:disabled { opacity: 0.6; cursor: not-allowed; }
        .builder-note { margin: 0.75rem 0 0; font-size: 0.8rem; color: var(--text); padding: 0.5rem; border-radius: var(--r-md); background: var(--sunken); border-left: 3px solid var(--warn); }
        .builder-empty { margin: 0; font-size: 0.8rem; color: var(--muted); }
        .section-list { margin: 0; padding-left: 1.1rem; display: grid; gap: 0.25rem; font-size: 0.85rem; color: var(--text); }
        .section-list li > * { vertical-align: middle; }
        .list-remove { margin-left: 0.5rem; min-height: 32px; padding: 0 8px; font-size: 0.75rem; }
        @media (max-width: 640px) {
          .page-builder { flex-direction: column; height: auto; }
          .builder-toolbar { width: auto; border-right: 0; border-bottom: 1px solid var(--border); }
          .section-palette { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); }
          .builder-canvas { border-radius: 0 0 8px 8px; }
          .list-remove { min-height: 44px; }
        }

        :global(.page-builder-node) {
          border: 2px solid var(--accent);
          border-radius: 8px;
          padding: 1rem;
          min-width: 180px;
          box-shadow: var(--shadow-sm);
          background: var(--surface);
          color: var(--text);
        }

        :global(.node-header) {
          display: flex;
          align-items: center;
          gap: 0.5rem;
          margin-bottom: 0.5rem;
          font-size: 0.875rem;
          font-weight: 600;
          color: var(--muted);
        }

        :global(.node-icon) {
          font-size: 1.2rem;
        }

        :global(.node-label) {
          text-transform: uppercase;
        }

        :global(.node-title) {
          font-size: 0.95rem;
          font-weight: 500;
          color: var(--text);
          padding: 0.5rem;
          width: 100%;
          text-align: left;
          border: 1px solid transparent;
          min-height: 36px;
          background: var(--sunken);
          border-radius: 4px;
          cursor: pointer;
          user-select: none;
        }

        :global(.node-title):hover {
          background: var(--hover);
        }

        :global(.node-input) {
          width: 100%;
          padding: 0.5rem;
          font-size: 0.95rem;
          border: 1px solid var(--accent);
          background: var(--surface);
          color: var(--text);
          border-radius: 4px;
          font-weight: 500;
        }

        :global(.node-handle) {
          margin-top: 0.5rem;
          text-align: center;
          font-size: 0.875rem;
          color: var(--muted);
          cursor: grab;
        }
      `}</style>
    </div>
  );
};

export default PageBuilder;
