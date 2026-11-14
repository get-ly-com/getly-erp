'use client';

import React, { useState, useCallback } from 'react';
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

const SECTION_TYPES = [
  { id: 'hero', label: 'Hero', icon: '🎯' },
  { id: 'features', label: 'Features', icon: '✨' },
  { id: 'testimonials', label: 'Testimonials', icon: '⭐' },
  { id: 'cta', label: 'CTA', icon: '🎬' },
  { id: 'form', label: 'Form', icon: '📝' },
  { id: 'gallery', label: 'Gallery', icon: '🖼️' },
  { id: 'text', label: 'Text', icon: '📄' },
  { id: 'divider', label: 'Divider', icon: '─' },
];

const SectionNode = ({ data }: any) => {
  const [isEditing, setIsEditing] = useState(false);
  const [title, setTitle] = useState(data.title);

  return (
    <div className="page-builder-node">
      <div className="node-header">
        <span className="node-icon">{data.icon}</span>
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
          autoFocus
        />
      ) : (
        <div
          className="node-title"
          onDoubleClick={() => setIsEditing(true)}
        >
          {title}
        </div>
      )}
      <div className="node-handle">↕️</div>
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
  const [nodes, setNodes, onNodesChange] = useNodesState(
    sections.map((section, index) => ({
      id: section.id,
      data: {
        label: section.type,
        icon: SECTION_TYPES.find(t => t.id === section.type)?.icon || '📦',
        title: section.title,
        onUpdate: handleSectionUpdate,
      },
      position: { x: 0, y: index * 150 },
      type: 'section',
    }))
  );

  const [edges, setEdges, onEdgesChange] = useEdgesState([]);

  const onConnect = useCallback(
    (connection: Connection) => setEdges((eds) => addEdge(connection, eds)),
    [setEdges]
  );

  function handleSectionUpdate(id: string, updates: Partial<PageSection>) {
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

    notifyChange();
  }

  const [nodes, setNodes, onNodesChange] = useNodesState(
    sections.map((section, index) => ({
      id: section.id,
      data: {
        label: section.type,
        icon: SECTION_TYPES.find(t => t.id === section.type)?.icon || '📦',
        title: section.title,
        onUpdate: handleSectionUpdate,
      },
      position: { x: 0, y: index * 150 },
      type: 'section',
    }))
  );

  const [edges, setEdges, onEdgesChange] = useEdgesState([]);

  const onConnect = useCallback(
    (connection: Connection) => setEdges((eds) => addEdge(connection, eds)),
    [setEdges]
  );

  const handleAddSection = useCallback((type: string) => {
    const newId = `section-${Date.now()}`;
    const sectionType = SECTION_TYPES.find(t => t.id === type);

    const newNode: Node = {
      id: newId,
      data: {
        label: type,
        icon: sectionType?.icon || '📦',
        title: sectionType?.label || 'New Section',
        onUpdate: handleSectionUpdate,
      },
      position: {
        x: 0,
        y: nodes.length * 150,
      },
      type: 'section',
    };

    setNodes((nds) => [...nds, newNode]);
    notifyChange();
  }, [nodes.length, setNodes, handleSectionUpdate, notifyChange]);

  const handleRemoveSection = useCallback((id: string) => {
    setNodes((nds) => nds.filter((n) => n.id !== id));
    setEdges((eds) => eds.filter((e) => e.source !== id && e.target !== id));
    notifyChange();
  }, [setNodes, setEdges, notifyChange]);

  return (
    <div className="page-builder">
      <div className="builder-toolbar">
        <h3>Add Sections</h3>
        <div className="section-palette">
          {SECTION_TYPES.map((sectionType) => (
            <button
              key={sectionType.id}
              className="palette-button"
              onClick={() => handleAddSection(sectionType.id)}
              title={sectionType.label}
            >
              <span className="button-icon">{sectionType.icon}</span>
              <span className="button-label">{sectionType.label}</span>
            </button>
          ))}
        </div>
      </div>

      <div className="builder-canvas">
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
          background: #f5f5f5;
          border-radius: 8px;
          overflow: hidden;
        }

        .builder-toolbar {
          width: 200px;
          background: white;
          border-right: 1px solid #e0e0e0;
          padding: 1rem;
          overflow-y: auto;
        }

        .builder-toolbar h3 {
          margin: 0 0 1rem 0;
          font-size: 0.875rem;
          font-weight: 600;
          color: #333;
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
          background: #f0f0f0;
          border: 1px solid #ddd;
          border-radius: 4px;
          cursor: pointer;
          transition: all 0.2s;
          font-size: 0.875rem;
        }

        .palette-button:hover {
          background: #e0e0e0;
          border-color: #999;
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
          background: white;
          border-radius: 0 8px 8px 0;
        }

        .page-builder-node {
          background: white;
          border: 2px solid #007bff;
          border-radius: 8px;
          padding: 1rem;
          min-width: 180px;
          box-shadow: 0 2px 4px rgba(0, 0, 0, 0.1);
        }

        .node-header {
          display: flex;
          align-items: center;
          gap: 0.5rem;
          margin-bottom: 0.5rem;
          font-size: 0.875rem;
          font-weight: 600;
          color: #666;
        }

        .node-icon {
          font-size: 1.2rem;
        }

        .node-label {
          text-transform: uppercase;
        }

        .node-title {
          font-size: 0.95rem;
          font-weight: 500;
          color: #333;
          padding: 0.5rem;
          background: #f9f9f9;
          border-radius: 4px;
          cursor: pointer;
          user-select: none;
        }

        .node-title:hover {
          background: #f0f0f0;
        }

        .node-input {
          width: 100%;
          padding: 0.5rem;
          font-size: 0.95rem;
          border: 1px solid #007bff;
          border-radius: 4px;
          font-weight: 500;
        }

        .node-handle {
          margin-top: 0.5rem;
          text-align: center;
          font-size: 0.875rem;
          color: #999;
          cursor: grab;
        }
      `}</style>
    </div>
  );
};

export default PageBuilder;
