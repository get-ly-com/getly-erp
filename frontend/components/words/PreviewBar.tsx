import { isPreviewing, stopPreview } from '@/lib/words/live';

// Shown on every page while this browser tab is trying out wording that isn't published
export default function WordsPreviewBar() {
  if (!isPreviewing()) return null;
  return (
    <div
      role="status"
      className="notice"
      style={{ display: 'flex', gap: 12, alignItems: 'center', flexWrap: 'wrap', marginBottom: 12 }}
    >
      <strong>You’re previewing draft wording</strong>
      <span>Only you see it, in this tab. Your data is real, so anything you save is saved.</span>
      <button type="button" className="small always" style={{ marginLeft: 'auto' }} onClick={stopPreview}>
        Stop preview
      </button>
    </div>
  );
}
