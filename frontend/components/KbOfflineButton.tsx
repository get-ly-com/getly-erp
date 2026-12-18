// kb-mobile: "Save for offline" on a knowledge base page. The saved copy is read in the phone view (/m/kb),
// which opens with no signal. Storage rules are in lib/kbOffline.ts.
import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { forgetOffline, getOffline, savePageOffline } from '@/lib/kbOffline';

export function KbOfflineButton({ pageId, className }: { pageId: string; className?: string }) {
  const [saved, setSaved] = useState<boolean | null>(null);
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    let live = true;
    getOffline(pageId).then((p) => { if (live) setSaved(!!p?.reasons.includes('saved')); }).catch(() => { if (live) setSaved(null); });
    return () => { live = false; };
  }, [pageId]);
  if (saved === null) return null;
  const toggle = async () => {
    setBusy(true);
    try {
      if (saved) { await forgetOffline(pageId, 'saved'); toast.success('No longer kept offline'); }
      else { await savePageOffline(pageId, 'saved'); toast.success('Saved for offline', { detail: 'Open it in the phone view: /m/kb' }); }
      setSaved(!saved);
    } catch (err: any) { toast.error(err.message); }
    finally { setBusy(false); }
  };
  return (
    <button type="button" className={className} aria-pressed={saved} disabled={busy} onClick={toggle}>
      {busy ? 'Saving…' : saved ? 'Saved offline' : 'Save for offline'}
    </button>
  );
}
