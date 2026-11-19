import Icon from '@/components/Icon';

// Shown at the top of a create form that the command palette filled in
export default function PreparedNote({ show = true, note }: { show?: boolean; note?: string }) {
  if (!show) return null;
  return (
    <div className="prepared-note" role="note">
      <Icon name="assistant" size={16} />
      <span><strong>AI prepared this — check before saving.</strong> Nothing is saved or sent until you press Save.{note ? ` ${note}` : ''}</span>
    </div>
  );
}
