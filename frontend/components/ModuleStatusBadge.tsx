import styles from '@/styles/module-status.module.css';

type Status = 'live' | 'beta' | 'coming';

interface ModuleStatusBadgeProps {
  status: Status;
  showLabel?: boolean;
}

const statusConfig = {
  live: { icon: '✓', label: 'Live', color: 'var(--good)' },
  beta: { icon: '○', label: 'Beta', color: 'var(--warn)' },
  coming: { icon: '🔒', label: 'Coming', color: 'var(--muted)' }
};

export default function ModuleStatusBadge({ status, showLabel = false }: ModuleStatusBadgeProps) {
  const config = statusConfig[status];
  return (
    <span className={styles.badge} data-status={status} title={config.label}>
      <span className={styles.icon}>{config.icon}</span>
      {showLabel && <span className={styles.label}>{config.label}</span>}
    </span>
  );
}
