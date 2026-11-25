import { KeyboardEvent } from 'react';

// Keyboard support for the simple `.tabs` strips (SectorKit, IndustryTools, ResKit):
// Left/Right (and Up/Down) move to the next tab and choose it, Home/End jump to the ends.
// Only the chosen tab is in the Tab order (roving tabindex), as the WAI-ARIA tabs pattern expects.
export function tabKeyDown(keys: string[], current: string, choose: (k: string) => void) {
  return (event: KeyboardEvent<HTMLElement>) => {
    if (!keys.length) return;
    const at = Math.max(0, keys.indexOf(current));
    let next = -1;
    if (event.key === 'ArrowRight' || event.key === 'ArrowDown') next = (at + 1) % keys.length;
    else if (event.key === 'ArrowLeft' || event.key === 'ArrowUp') next = (at - 1 + keys.length) % keys.length;
    else if (event.key === 'Home') next = 0;
    else if (event.key === 'End') next = keys.length - 1;
    if (next < 0) return;
    event.preventDefault();
    choose(keys[next]);
    const list = event.currentTarget;
    requestAnimationFrame(() => (list.querySelectorAll<HTMLElement>('[role="tab"]')[next])?.focus());
  };
}

/** Props for one tab button. Pass `panelId` only when the caller renders the panel with that id. */
export function tabProps(key: string, chosen: boolean, panelId?: string) {
  return {
    role: 'tab' as const,
    type: 'button' as const,
    'aria-selected': chosen,
    tabIndex: chosen ? 0 : -1,
    ...(panelId ? { 'aria-controls': panelId, id: `${panelId}-tab-${key}` } : {}),
  };
}
