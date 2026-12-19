import React, { useEffect, useState } from 'react';
import { AlertCircle, TrendingUp, ArrowRight } from 'lucide-react';
import Link from 'next/link';

interface TransactionMeter {
  used: number;
  limit: number;
  percent_used: number;
  alert_shown: boolean;
  hard_blocked: boolean;
}

interface TransactionCapAlertProps {
  meter: TransactionMeter;
  plan: string;
}

export function TransactionCapAlert({ meter, plan }: TransactionCapAlertProps) {
  const [alertLevel, setAlertLevel] = useState<'info' | 'warning' | 'urgent' | 'critical'>('info');
  const [message, setMessage] = useState('');
  const remaining = meter.limit - meter.used;
  const percentLeft = 100 - meter.percent_used;

  useEffect(() => {
    if (meter.hard_blocked) {
      setAlertLevel('critical');
      setMessage('Transaction limit exceeded. Service is now read-only. Upgrade to Pro to continue.');
    } else if (meter.percent_used >= 95) {
      setAlertLevel('urgent');
      setMessage(
        `URGENT: You have ${remaining.toLocaleString()} transactions left this month. ` +
        `Upgrade now to Pro (500,000/month) to continue.`
      );
    } else if (meter.percent_used >= 85) {
      setAlertLevel('warning');
      setMessage(
        `You're at ${meter.used.toLocaleString()} of ${meter.limit.toLocaleString()} transactions ` +
        `(${meter.percent_used}%). Only ${remaining.toLocaleString()} left. Upgrade to Pro for 500k/month.`
      );
    } else if (meter.percent_used >= 70) {
      setAlertLevel('info');
      setMessage(
        `You're using ${meter.used.toLocaleString()} of ${meter.limit.toLocaleString()} transactions ` +
        `(${meter.percent_used}%). Upgrade to Pro for 500,000/month.`
      );
    }
  }, [meter]);

  if (meter.percent_used < 70) return null;

  const bgColor = {
    info: 'bg-blue-50 border-blue-200',
    warning: 'bg-yellow-50 border-yellow-200',
    urgent: 'bg-orange-50 border-orange-200',
    critical: 'bg-red-50 border-red-200',
  }[alertLevel];

  const iconColor = {
    info: 'text-blue-600',
    warning: 'text-yellow-600',
    urgent: 'text-orange-600',
    critical: 'text-red-600',
  }[alertLevel];

  const textColor = {
    info: 'text-blue-800',
    warning: 'text-yellow-800',
    urgent: 'text-orange-800',
    critical: 'text-red-800',
  }[alertLevel];

  const buttonColor = {
    info: 'bg-blue-600 hover:bg-blue-700',
    warning: 'bg-yellow-600 hover:bg-yellow-700',
    urgent: 'bg-orange-600 hover:bg-orange-700',
    critical: 'bg-red-600 hover:bg-red-700',
  }[alertLevel];

  return (
    <div className={`border ${bgColor} rounded-lg p-4 mb-4`}>
      <div className="flex items-start gap-4">
        <AlertCircle className={`${iconColor} flex-shrink-0 mt-0.5`} size={20} />
        <div className="flex-grow">
          <h3 className={`${textColor} font-semibold mb-1`}>
            Transaction Limit Alert
          </h3>
          <p className={`${textColor} text-sm mb-3`}>{message}</p>

          {/* Usage bar */}
          <div className="mb-3">
            <div className="flex justify-between text-xs mb-1">
              <span className={textColor}>
                {meter.used.toLocaleString()} / {meter.limit.toLocaleString()}
              </span>
              <span className={textColor}>{meter.percent_used}%</span>
            </div>
            <div className="w-full bg-gray-200 rounded-full h-2">
              <div
                className={`h-2 rounded-full transition-all ${
                  alertLevel === 'critical' ? 'bg-red-600' :
                  alertLevel === 'urgent' ? 'bg-orange-600' :
                  alertLevel === 'warning' ? 'bg-yellow-600' :
                  'bg-blue-600'
                }`}
                style={{ width: `${Math.min(meter.percent_used, 100)}%` }}
              />
            </div>
          </div>

          {/* CTA Button */}
          <div className="flex gap-2">
            <Link href="/dashboard/billing/plans?targetPlan=pro">
              <button
                className={`${buttonColor} text-white px-4 py-2 rounded font-semibold text-sm flex items-center gap-2`}
              >
                Upgrade to Pro <ArrowRight size={16} />
              </button>
            </Link>
            <Link href="/dashboard/analytics/transactions">
              <button className={`${textColor} px-4 py-2 rounded font-semibold text-sm flex items-center gap-2 hover:bg-gray-100`}>
                View Usage <TrendingUp size={16} />
              </button>
            </Link>
          </div>
        </div>
      </div>
    </div>
  );
}
