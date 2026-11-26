/**
 * Email Template Selector for Cold Email Campaigns
 * Browse, preview, and select from professional template library
 */

import React, { useState } from 'react';
import { EMAIL_TEMPLATE_LIBRARY, EmailTemplate } from '@/lib/email-templates';

interface EmailTemplateSelectorProps {
  stepNumber: number;
  onSelectTemplate: (template: EmailTemplate) => void;
  onClose: () => void;
}

export default function EmailTemplateSelector({
  stepNumber,
  onSelectTemplate,
  onClose,
}: EmailTemplateSelectorProps) {
  const [filterStyle, setFilterStyle] = useState<string | null>(null);
  const [previewTemplate, setPreviewTemplate] = useState<EmailTemplate | null>(null);

  const stepNames = [
    'Opening Email',
    'Follow-up 1: Education',
    'Follow-up 2: Social Proof',
    'Follow-up 3: Urgency',
    'Follow-up 4: Re-engagement',
  ];

  const filteredTemplates = filterStyle
    ? EMAIL_TEMPLATE_LIBRARY.filter(t => t.style === filterStyle)
    : EMAIL_TEMPLATE_LIBRARY;

  const styles = ['minimal', 'professional', 'bold', 'warm', 'energetic'];

  return (
    <div className="fixed inset-0 bg-black bg-opacity-50 flex items-center justify-center z-50 p-4">
      <div className="bg-white rounded-lg max-w-5xl w-full max-h-[90vh] flex flex-col">
        {/* Header */}
        <div className="border-b p-6 flex justify-between items-center">
          <div>
            <h2 className="text-2xl font-bold">Select Email Template</h2>
            <p className="text-gray-600 mt-1">Step {stepNumber}: {stepNames[stepNumber - 1]}</p>
          </div>
          <button onClick={onClose} className="text-2xl text-gray-400 hover:text-gray-600">
            ✕
          </button>
        </div>

        {/* Content */}
        <div className="flex flex-1 overflow-hidden">
          {/* Template List */}
          <div className="w-1/3 border-r overflow-y-auto">
            {/* Style Filter */}
            <div className="sticky top-0 bg-gray-50 p-4 border-b">
              <p className="text-xs font-semibold text-gray-700 mb-2">FILTER BY STYLE</p>
              <div className="space-y-2">
                <button
                  onClick={() => setFilterStyle(null)}
                  className={`w-full text-left px-3 py-2 rounded text-sm ${
                    filterStyle === null
                      ? 'bg-blue-100 text-blue-900 font-medium'
                      : 'hover:bg-gray-100'
                  }`}
                >
                  All Templates ({EMAIL_TEMPLATE_LIBRARY.length})
                </button>
                {styles.map(style => {
                  const count = EMAIL_TEMPLATE_LIBRARY.filter(t => t.style === style).length;
                  return (
                    <button
                      key={style}
                      onClick={() => setFilterStyle(style)}
                      className={`w-full text-left px-3 py-2 rounded text-sm capitalize ${
                        filterStyle === style
                          ? 'bg-blue-100 text-blue-900 font-medium'
                          : 'hover:bg-gray-100'
                      }`}
                    >
                      {style} ({count})
                    </button>
                  );
                })}
              </div>
            </div>

            {/* Template List Items */}
            <div className="p-4 space-y-2">
              {filteredTemplates.map(template => (
                <button
                  key={template.id}
                  onClick={() => setPreviewTemplate(template)}
                  className={`w-full text-left p-3 rounded border-2 transition ${
                    previewTemplate?.id === template.id
                      ? 'border-blue-500 bg-blue-50'
                      : 'border-gray-200 hover:border-gray-300'
                  }`}
                >
                  <div className="font-medium text-sm text-gray-900">{template.name}</div>
                  <div className="text-xs text-gray-500 mt-1 capitalize">{template.style}</div>
                  {template.conversionOptimized && (
                    <div className="text-xs text-green-700 bg-green-100 inline-block px-2 py-1 rounded mt-2">
                      ⭐ High Converting
                    </div>
                  )}
                </button>
              ))}
            </div>
          </div>

          {/* Preview */}
          <div className="flex-1 flex flex-col">
            {previewTemplate ? (
              <>
                {/* Preview Header */}
                <div className="bg-gray-50 p-4 border-b">
                  <h3 className="font-semibold">{previewTemplate.name}</h3>
                  <p className="text-sm text-gray-600">
                    Style: <span className="capitalize font-medium">{previewTemplate.style}</span>
                  </p>
                </div>

                {/* Preview Content */}
                <div className="flex-1 overflow-y-auto">
                  <iframe
                    srcDoc={previewTemplate.html}
                    className="w-full h-full border-0"
                    title="Email Preview"
                  />
                </div>

                {/* Action Buttons */}
                <div className="border-t bg-gray-50 p-4 flex gap-3">
                  <button
                    onClick={() => onSelectTemplate(previewTemplate)}
                    className="flex-1 px-4 py-2 bg-blue-600 text-white rounded-lg hover:bg-blue-700 font-medium"
                  >
                    Use This Template
                  </button>
                  <button
                    onClick={() => setPreviewTemplate(null)}
                    className="px-4 py-2 border rounded-lg hover:bg-gray-100"
                  >
                    View Another
                  </button>
                </div>
              </>
            ) : (
              <div className="flex-1 flex items-center justify-center text-gray-500">
                <div className="text-center">
                  <div className="text-6xl mb-4">👈</div>
                  <p>Select a template to preview</p>
                </div>
              </div>
            )}
          </div>
        </div>
      </div>
    </div>
  );
}
