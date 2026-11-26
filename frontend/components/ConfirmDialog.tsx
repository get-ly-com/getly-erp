import { useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { ConfirmOptions, ConfirmWording, confirmWording } from '@/lib/confirmWording';

// The app's own "Are you sure?" box, used instead of the browser's window.confirm().
// Call from anywhere, no hook needed; it resolves true when the person confirms:
//   if (!(await confirmDialog('Delete this invoice? This can’t be undone.'))) return;
//   await confirmDialog('Send 12 reminders?', { confirmLabel: 'Send reminders' })
// The title, detail line, button labels and danger colour are worked out from the message
// (lib/confirmWording.ts) and can be overridden with options.
// <ConfirmProvider /> is mounted once in pages/_app.tsx.

type Pending = ConfirmWording & { id: number; resolve: (ok: boolean) => void };

let nextId = 1;
let queue: Pending[] = [];
const listeners = new Set<(list: Pending[]) => void>();
const publish = () => listeners.forEach((listener) => listener(queue));

export function confirmDialog(message: unknown, options?: ConfirmOptions): Promise<boolean> {
  // No provider mounted (server render or a page outside _app): fall back to the browser's box
  if (typeof window === 'undefined') return Promise.resolve(false);
  if (!listeners.size) return Promise.resolve(window.confirm(String(message ?? '')));
  return new Promise<boolean>((resolve) => {
    queue = [...queue, { ...confirmWording(message, options), id: nextId++, resolve }];
    publish();
  });
}

function answer(id: number, ok: boolean) {
  const item = queue.find((entry) => entry.id === id);
  queue = queue.filter((entry) => entry.id !== id);
  publish();
  item?.resolve(ok);
}

export function ConfirmProvider() {
  const [list, setList] = useState<Pending[]>(queue);

  useEffect(() => {
    listeners.add(setList);
    return () => {
      listeners.delete(setList);
    };
  }, []);

  const current = list[0];

  if (!current) return null;

  return (
    <div
      className="confirm-layer"
      onMouseDown={(event) => { if ((event.target as HTMLElement).classList?.contains('modal-back')) answer(current.id, false); }}
    >
      <Modal key={current.id} title={current.title} onClose={() => answer(current.id, false)}>
        {current.detail && <p className="confirm-detail wrap">{current.detail}</p>}
        <div className="form-actions">
          {/* Destructive questions start on the safe button, so a stray Enter doesn't delete anything */}
          <button type="button" autoFocus={current.danger} onClick={() => answer(current.id, false)}>{current.cancelLabel}</button>
          <button
            type="button"
            autoFocus={!current.danger}
            className={current.danger ? 'primary danger' : 'primary'}
            onClick={() => answer(current.id, true)}
          >
            {current.confirmLabel}
          </button>
        </div>
      </Modal>
    </div>
  );
}
