import React, { useState } from 'react';

interface Token {
  id: string;
  type: string;
  created_at: string;
  verified: boolean;
  hash: string;
  control_id: string;
}

interface Props {
  tokens: Token[];
  companyName?: string;
}

export const EvidenceTokenDisplay: React.FC<Props> = ({ tokens, companyName = 'Your Company' }) => {
  const [copied, setCopied] = useState<string | null>(null);

  const copyToClipboard = (text: string, id: string) => {
    navigator.clipboard.writeText(text);
    setCopied(id);
    setTimeout(() => setCopied(null), 2000);
  };

  const latestToken = tokens[0];

  return (
    <div className="rounded-lg border border-gray-200 dark:border-gray-700 p-6 bg-gradient-to-br from-green-50 to-emerald-50 dark:from-green-900/20 dark:to-emerald-900/20">
      <h3 className="text-sm font-semibold text-gray-600 dark:text-gray-300 mb-4 flex items-center gap-2">
        🔐 Compliance Certificate Token
      </h3>

      {latestToken ? (
        <div className="space-y-4">
          <div className="bg-white dark:bg-gray-900 rounded-lg p-4 border border-green-200 dark:border-green-800">
            <p className="text-xs text-gray-600 dark:text-gray-400 mb-2">Certificate</p>
            <p className="text-sm font-mono text-gray-900 dark:text-gray-100 break-all">
              {latestToken.hash}
            </p>
            <button
              onClick={() => copyToClipboard(latestToken.hash, latestToken.id)}
              className="mt-2 text-xs px-3 py-1 rounded bg-green-100 dark:bg-green-900/40 text-green-700 dark:text-green-300 hover:bg-green-200 dark:hover:bg-green-900/60 transition"
            >
              {copied === latestToken.id ? 'Copied!' : 'Copy Token'}
            </button>
          </div>

          <div className="grid grid-cols-2 gap-3">
            <div className="bg-white dark:bg-gray-900 rounded p-3">
              <p className="text-xs text-gray-600 dark:text-gray-400">Type</p>
              <p className="text-sm font-medium text-gray-900 dark:text-gray-100">
                {latestToken.type}
              </p>
            </div>
            <div className="bg-white dark:bg-gray-900 rounded p-3">
              <p className="text-xs text-gray-600 dark:text-gray-400">Status</p>
              <p className="flex items-center gap-1">
                <span
                  className={`w-2 h-2 rounded-full ${
                    latestToken.verified ? 'bg-green-500' : 'bg-yellow-500'
                  }`}
                />
                <span className="text-sm font-medium text-gray-900 dark:text-gray-100">
                  {latestToken.verified ? 'Verified' : 'Pending'}
                </span>
              </p>
            </div>
          </div>

          <div className="bg-white dark:bg-gray-900 rounded p-3">
            <p className="text-xs text-gray-600 dark:text-gray-400 mb-1">Use This Token To:</p>
            <ul className="text-xs text-gray-700 dark:text-gray-300 space-y-1 list-disc list-inside">
              <li>Share with customers to verify compliance instantly</li>
              <li>Submit to regulators for automatic verification</li>
              <li>Publish in your supply chain network</li>
            </ul>
          </div>

          <div className="text-xs text-gray-600 dark:text-gray-400">
            Issued {new Date(latestToken.created_at).toLocaleDateString()}
          </div>
        </div>
      ) : (
        <div className="text-center py-8 text-gray-600 dark:text-gray-400">
          <p className="text-sm">No compliance tokens generated yet</p>
          <p className="text-xs mt-1">Complete compliance checks to generate certificates</p>
        </div>
      )}
    </div>
  );
};
