'use client';

import React, { useState } from 'react';

export interface FormField {
  id: string;
  name: string;
  label: string;
  field_type: 'text' | 'email' | 'phone' | 'select' | 'checkbox' | 'radio' | 'textarea';
  placeholder?: string;
  required: boolean;
  validation_rules?: Record<string, any>;
  options?: Array<{ value: string; label: string }>;
  order_index: number;
}

interface FormBuilderProps {
  fields?: FormField[];
  onChange?: (fields: FormField[]) => void;
  onSubmit?: (formData: Record<string, any>) => void;
}

const FIELD_TYPES = [
  { id: 'text', label: 'Text', icon: '📝' },
  { id: 'email', label: 'Email', icon: '📧' },
  { id: 'phone', label: 'Phone', icon: '📱' },
  { id: 'textarea', label: 'Text Area', icon: '📄' },
  { id: 'select', label: 'Dropdown', icon: '▼' },
  { id: 'checkbox', label: 'Checkbox', icon: '☑️' },
  { id: 'radio', label: 'Radio', icon: '◯' },
];

export const FormBuilder: React.FC<FormBuilderProps> = ({
  fields = [],
  onChange,
  onSubmit,
}) => {
  const [formFields, setFormFields] = useState<FormField[]>(fields);
  const [editingField, setEditingField] = useState<string | null>(null);
  const [isPreview, setIsPreview] = useState(false);

  const handleAddField = (fieldType: string) => {
    const newField: FormField = {
      id: `field-${Date.now()}`,
      name: fieldType + '_' + Date.now(),
      label: fieldType.charAt(0).toUpperCase() + fieldType.slice(1),
      field_type: fieldType as FormField['field_type'],
      placeholder: '',
      required: false,
      order_index: formFields.length,
      options: fieldType === 'select' || fieldType === 'radio' ? [{ value: '', label: 'Option 1' }] : undefined,
    };

    const updated = [...formFields, newField];
    setFormFields(updated);
    onChange?.(updated);
  };

  const handleRemoveField = (id: string) => {
    const updated = formFields
      .filter(f => f.id !== id)
      .map((f, idx) => ({ ...f, order_index: idx }));
    setFormFields(updated);
    onChange?.(updated);
  };

  const handleUpdateField = (id: string, updates: Partial<FormField>) => {
    const updated = formFields.map(f =>
      f.id === id ? { ...f, ...updates } : f
    );
    setFormFields(updated);
    onChange?.(updated);
  };

  const handleReorderFields = (fromIndex: number, toIndex: number) => {
    const updated = [...formFields];
    const [removed] = updated.splice(fromIndex, 1);
    updated.splice(toIndex, 0, removed);

    const reordered = updated.map((f, idx) => ({
      ...f,
      order_index: idx,
    }));

    setFormFields(reordered);
    onChange?.(reordered);
  };

  if (isPreview) {
    return (
      <div className="form-preview">
        <div className="preview-header">
          <h2>Form Preview</h2>
          <button onClick={() => setIsPreview(false)}>← Back to Editor</button>
        </div>
        <FormPreview fields={formFields} onSubmit={onSubmit} />
      </div>
    );
  }

  return (
    <div className="form-builder">
      <div className="builder-header">
        <h2>Form Builder</h2>
        <button className="preview-btn" onClick={() => setIsPreview(true)}>
          👁️ Preview
        </button>
      </div>

      <div className="builder-content">
        <div className="field-palette">
          <h3>Add Field</h3>
          <div className="field-buttons">
            {FIELD_TYPES.map(type => (
              <button
                key={type.id}
                className="field-button"
                onClick={() => handleAddField(type.id)}
                title={type.label}
              >
                <span className="field-icon">{type.icon}</span>
                <span className="field-label">{type.label}</span>
              </button>
            ))}
          </div>
        </div>

        <div className="field-list">
          <h3>Form Fields ({formFields.length})</h3>
          {formFields.length === 0 ? (
            <div className="empty-state">
              <p>No fields yet. Add fields from the left panel.</p>
            </div>
          ) : (
            <div className="fields">
              {formFields.map((field, index) => (
                <div key={field.id} className="field-item">
                  <div className="field-header">
                    <div className="field-grip">⋮⋮</div>
                    <div className="field-info">
                      <div className="field-name">{field.label}</div>
                      <div className="field-type">{field.field_type}</div>
                    </div>
                    <div className="field-actions">
                      <button
                        className="action-btn edit"
                        onClick={() => setEditingField(field.id)}
                      >
                        ✏️
                      </button>
                      <button
                        className="action-btn delete"
                        onClick={() => handleRemoveField(field.id)}
                      >
                        🗑️
                      </button>
                    </div>
                  </div>

                  {editingField === field.id && (
                    <div className="field-editor">
                      <div className="editor-group">
                        <label>Field Label</label>
                        <input
                          type="text"
                          value={field.label}
                          onChange={(e) =>
                            handleUpdateField(field.id, { label: e.target.value })
                          }
                          placeholder="Field label"
                        />
                      </div>

                      <div className="editor-group">
                        <label>Placeholder</label>
                        <input
                          type="text"
                          value={field.placeholder || ''}
                          onChange={(e) =>
                            handleUpdateField(field.id, { placeholder: e.target.value })
                          }
                          placeholder="Placeholder text"
                        />
                      </div>

                      <div className="editor-group checkbox">
                        <label>
                          <input
                            type="checkbox"
                            checked={field.required}
                            onChange={(e) =>
                              handleUpdateField(field.id, { required: e.target.checked })
                            }
                          />
                          Required field
                        </label>
                      </div>

                      {(field.field_type === 'select' || field.field_type === 'radio') && (
                        <div className="editor-group">
                          <label>Options</label>
                          {field.options?.map((opt, idx) => (
                            <div key={idx} className="option-input">
                              <input
                                type="text"
                                value={opt.label}
                                onChange={(e) => {
                                  const newOptions = [...(field.options || [])];
                                  newOptions[idx] = {
                                    ...opt,
                                    label: e.target.value,
                                  };
                                  handleUpdateField(field.id, { options: newOptions });
                                }}
                                placeholder="Option label"
                              />
                            </div>
                          ))}
                          <button
                            className="add-option-btn"
                            onClick={() => {
                              const newOptions = [...(field.options || [])];
                              newOptions.push({ value: '', label: 'New Option' });
                              handleUpdateField(field.id, { options: newOptions });
                            }}
                          >
                            + Add Option
                          </button>
                        </div>
                      )}

                      <button
                        className="done-btn"
                        onClick={() => setEditingField(null)}
                      >
                        Done
                      </button>
                    </div>
                  )}
                </div>
              ))}
            </div>
          )}
        </div>
      </div>

      <style jsx>{`
        .form-builder {
          background: white;
          border-radius: 8px;
          overflow: hidden;
          box-shadow: 0 2px 8px rgba(0, 0, 0, 0.1);
        }

        .builder-header {
          display: flex;
          justify-content: space-between;
          align-items: center;
          padding: 1.5rem;
          border-bottom: 1px solid #e0e0e0;
        }

        .builder-header h2 {
          margin: 0;
          font-size: 1.5rem;
        }

        .preview-btn {
          padding: 0.5rem 1rem;
          background: #007bff;
          color: white;
          border: none;
          border-radius: 4px;
          cursor: pointer;
          font-weight: 500;
        }

        .preview-btn:hover {
          background: #0056b3;
        }

        .builder-content {
          display: grid;
          grid-template-columns: 200px 1fr;
          gap: 0;
        }

        .field-palette {
          padding: 1.5rem;
          background: #f9f9f9;
          border-right: 1px solid #e0e0e0;
        }

        .field-palette h3 {
          margin: 0 0 1rem 0;
          font-size: 0.95rem;
          font-weight: 600;
        }

        .field-buttons {
          display: flex;
          flex-direction: column;
          gap: 0.5rem;
        }

        .field-button {
          display: flex;
          align-items: center;
          gap: 0.5rem;
          padding: 0.75rem;
          background: white;
          border: 1px solid #ddd;
          border-radius: 4px;
          cursor: pointer;
          transition: all 0.2s;
          font-size: 0.85rem;
        }

        .field-button:hover {
          background: #f0f0f0;
          border-color: #007bff;
        }

        .field-icon {
          font-size: 1.1rem;
        }

        .field-label {
          flex: 1;
          text-align: left;
        }

        .field-list {
          padding: 1.5rem;
        }

        .field-list h3 {
          margin: 0 0 1rem 0;
          font-size: 1rem;
          font-weight: 600;
        }

        .empty-state {
          text-align: center;
          padding: 2rem;
          color: #999;
        }

        .fields {
          display: flex;
          flex-direction: column;
          gap: 0.75rem;
        }

        .field-item {
          border: 1px solid #ddd;
          border-radius: 4px;
          overflow: hidden;
        }

        .field-header {
          display: flex;
          align-items: center;
          gap: 0.75rem;
          padding: 1rem;
          background: #f9f9f9;
          cursor: pointer;
        }

        .field-header:hover {
          background: #f0f0f0;
        }

        .field-grip {
          color: #ccc;
          font-size: 0.8rem;
          cursor: grab;
        }

        .field-info {
          flex: 1;
        }

        .field-name {
          font-weight: 500;
          color: #333;
        }

        .field-type {
          font-size: 0.85rem;
          color: #999;
        }

        .field-actions {
          display: flex;
          gap: 0.5rem;
        }

        .action-btn {
          padding: 0.35rem 0.5rem;
          background: none;
          border: 1px solid #ddd;
          border-radius: 3px;
          cursor: pointer;
          font-size: 0.9rem;
        }

        .action-btn:hover {
          background: white;
        }

        .field-editor {
          padding: 1rem;
          border-top: 1px solid #ddd;
          background: white;
        }

        .editor-group {
          margin-bottom: 1rem;
        }

        .editor-group label {
          display: block;
          font-size: 0.85rem;
          font-weight: 600;
          margin-bottom: 0.4rem;
          color: #333;
        }

        .editor-group input[type="text"] {
          width: 100%;
          padding: 0.5rem;
          border: 1px solid #ddd;
          border-radius: 3px;
          font-size: 0.9rem;
        }

        .editor-group.checkbox label {
          display: flex;
          align-items: center;
          gap: 0.5rem;
        }

        .editor-group.checkbox input {
          margin: 0;
          width: auto;
        }

        .option-input {
          display: flex;
          gap: 0.5rem;
          margin-bottom: 0.5rem;
        }

        .option-input input {
          flex: 1;
          padding: 0.4rem;
          border: 1px solid #ddd;
          border-radius: 3px;
          font-size: 0.85rem;
        }

        .add-option-btn {
          padding: 0.4rem 0.8rem;
          background: #f0f0f0;
          border: 1px dashed #ddd;
          border-radius: 3px;
          cursor: pointer;
          font-size: 0.85rem;
        }

        .done-btn {
          padding: 0.5rem 1rem;
          background: #28a745;
          color: white;
          border: none;
          border-radius: 3px;
          cursor: pointer;
          font-weight: 500;
        }

        .done-btn:hover {
          background: #218838;
        }
      `}</style>
    </div>
  );
};

interface FormPreviewProps {
  fields: FormField[];
  onSubmit?: (data: Record<string, any>) => void;
}

const FormPreview: React.FC<FormPreviewProps> = ({ fields, onSubmit }) => {
  const [formData, setFormData] = useState<Record<string, any>>({});

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    onSubmit?.(formData);
  };

  const handleChange = (name: string, value: any) => {
    setFormData(prev => ({ ...prev, [name]: value }));
  };

  return (
    <form className="form-preview-content" onSubmit={handleSubmit}>
      {fields.map(field => (
        <div key={field.id} className="form-field">
          <label htmlFor={field.id}>{field.label}</label>
          {field.field_type === 'text' && (
            <input
              id={field.id}
              type="text"
              placeholder={field.placeholder}
              required={field.required}
              onChange={(e) => handleChange(field.name, e.target.value)}
            />
          )}
          {field.field_type === 'email' && (
            <input
              id={field.id}
              type="email"
              placeholder={field.placeholder}
              required={field.required}
              onChange={(e) => handleChange(field.name, e.target.value)}
            />
          )}
          {field.field_type === 'phone' && (
            <input
              id={field.id}
              type="tel"
              placeholder={field.placeholder}
              required={field.required}
              onChange={(e) => handleChange(field.name, e.target.value)}
            />
          )}
          {field.field_type === 'textarea' && (
            <textarea
              id={field.id}
              placeholder={field.placeholder}
              required={field.required}
              onChange={(e) => handleChange(field.name, e.target.value)}
            />
          )}
          {field.field_type === 'select' && (
            <select
              id={field.id}
              required={field.required}
              onChange={(e) => handleChange(field.name, e.target.value)}
            >
              <option value="">Select {field.label}</option>
              {field.options?.map(opt => (
                <option key={opt.value} value={opt.value}>{opt.label}</option>
              ))}
            </select>
          )}
        </div>
      ))}
      <button type="submit" className="submit-btn">Submit</button>
    </form>
  );
};

export default FormBuilder;
