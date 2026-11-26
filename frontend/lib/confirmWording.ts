// Turns a one-line question like "Delete this invoice? This can't be undone." into the parts of a
// confirm dialog: a title, an optional detail line, the button labels and whether it is destructive.
// Kept free of React so it can be unit tested.

export type ConfirmOptions = {
  title?: string;
  detail?: string;
  confirmLabel?: string;
  cancelLabel?: string;
  danger?: boolean;
};

export type ConfirmWording = Required<Omit<ConfirmOptions, 'detail'>> & { detail?: string };

const DANGER = /\b(delete|remove|void|cancel|revoke|disconnect|reverse|discard|archive|clear|reset|scrap|waive|reject|decline|terminate|end|close|freeze|unpublish|deactivate|turn off|stop|wipe|erase|overwrite|replace|write off|refund|unlink|forget|block|ban|suspend|retire|drop|purge|dismiss|undo|no-show)\b|can[’']?t be undone|cannot be undone|permanent|for good|lose|loses|lost/i;

// First words we can safely turn into the button label ("Delete this?" -> "Delete")
const VERBS = new Set([
  'delete', 'remove', 'void', 'revoke', 'disconnect', 'reverse', 'discard', 'archive', 'clear', 'reset', 'scrap', 'waive',
  'reject', 'decline', 'terminate', 'end', 'close', 'freeze', 'unfreeze', 'unpublish', 'publish', 'deactivate', 'activate',
  'stop', 'wipe', 'erase', 'overwrite', 'replace', 'refund', 'unlink', 'forget', 'block', 'unblock', 'ban', 'suspend',
  'retire', 'drop', 'purge', 'dismiss', 'restore', 'send', 'post', 'apply', 'approve', 'accept', 'submit', 'run', 'open',
  'reopen', 'mark', 'move', 'merge', 'split', 'convert', 'issue', 'resend', 'release', 'lock', 'unlock', 'pay', 'charge',
  'confirm', 'finalise', 'finalize', 'complete', 'start', 'restart', 'resume', 'pause', 'skip', 'import', 'export',
  'generate', 'rebuild', 'recalculate', 'sync', 'make', 'create', 'copy', 'duplicate', 'regenerate', 'rotate', 'transfer',
  'sign', 'share', 'invite', 'enable', 'disable', 'promote', 'demote', 'lose', 'leave', 'kick', 'withdraw', 'settle',
  'write', 'book', 'claim', 'return', 'assign', 'unassign', 'detach', 'attach', 'replay', 'retry', 'rerun', 'redo', 'undo'
]);

const cap = (word: string) => word.charAt(0).toUpperCase() + word.slice(1);

export function confirmWording(message: unknown, options: ConfirmOptions = {}): ConfirmWording {
  const text = String(message ?? '').trim() || 'Are you sure?';

  // Title is the first line, or the first sentence when it is all one line
  let title = text;
  let detail: string | undefined;
  const newline = text.indexOf('\n');
  if (newline > 0) {
    title = text.slice(0, newline).trim();
    detail = text.slice(newline + 1).trim() || undefined;
  } else {
    const match = text.match(/^(.+?[?.!])\s+(\S[\s\S]*)$/);
    if (match && match[1].length >= 8) {
      title = match[1].trim();
      detail = match[2].trim();
    }
  }

  const danger = options.danger ?? DANGER.test(text);
  const first = (title.match(/^[A-Za-z]+/)?.[0] || '').toLowerCase();
  const second = (title.match(/^[A-Za-z]+\s+([A-Za-z]+)/)?.[1] || '').toLowerCase();

  let confirmLabel = 'Confirm';
  let cancelLabel = 'Cancel';
  if (first === 'cancel') {
    // "Cancel this order?" -> the buttons must not both say Cancel
    confirmLabel = 'Yes, cancel';
    cancelLabel = 'Go back';
  } else if (first === 'turn' && (second === 'off' || second === 'on')) {
    confirmLabel = `Turn ${second}`;
  } else if (first === 'write' && second === 'off') {
    confirmLabel = 'Write off';
  } else if (VERBS.has(first)) {
    confirmLabel = cap(first);
  } else if (danger) {
    confirmLabel = 'Yes, continue';
  }

  return {
    title: options.title ?? title,
    detail: options.detail ?? detail,
    confirmLabel: options.confirmLabel ?? confirmLabel,
    cancelLabel: options.cancelLabel ?? cancelLabel,
    danger
  };
}
