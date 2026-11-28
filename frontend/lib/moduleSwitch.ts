// Turning a module on or off with its dependencies (MODULES[].needs in lib/modules.ts).
// On: if it needs modules that are off, offer to turn those on too ("Only X" adds just the one).
// Off: if switched-on modules need it, say which and ask before turning it off.
// Returns the new list of switched-on module keys; the caller saves it as before.
import { confirmDialog } from '@/components/ConfirmDialog';
import { missingNeeds, neededBy } from '@/lib/modules';
import { ALL_PRODUCTS } from '@/lib/nav';

const nameOf = (key: string) => ALL_PRODUCTS.find((p) => p.key === key && !p.alias)?.name || key;
const names = (keys: string[]) => {
  const n = keys.map(nameOf);
  return n.length > 1 ? `${n.slice(0, -1).join(', ')} and ${n[n.length - 1]}` : n[0] || '';
};

export async function switchModule(key: string, on: string[]): Promise<string[]> {
  const name = nameOf(key);
  if (on.includes(key)) {
    const users = neededBy(key, on);
    if (users.length) {
      const ok = await confirmDialog(`${names(users)} ${users.length > 1 ? 'need' : 'needs'} ${name}. Turn ${name} off anyway?`, {
        title: `Turn off ${name}?`,
        detail: `${names(users)} ${users.length > 1 ? 'stay' : 'stays'} switched on but may not work fully without ${name}.`,
        confirmLabel: `Turn off ${name}`,
        cancelLabel: 'Keep it on',
        danger: false
      });
      if (!ok) return on;
    }
    return on.filter((k) => k !== key);
  }
  const missing = missingNeeds(key, on);
  if (!missing.length) return [...on, key];
  const all = await confirmDialog(`${name} needs ${names(missing)}. Turn ${missing.length > 1 ? 'them' : 'it'} on too?`, {
    title: `${name} needs ${names(missing)}`,
    detail: `${name} works with ${names(missing)}, which ${missing.length > 1 ? 'are' : 'is'} switched off.`,
    confirmLabel: missing.length > 1 ? 'Turn on all' : 'Turn on both',
    cancelLabel: `Only ${name}`,
    danger: false
  });
  return all ? [...on, ...missing, key] : [...on, key];
}
