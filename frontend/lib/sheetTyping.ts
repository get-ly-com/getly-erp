// Text in the cell editor or the formula bar that hasn't gone into the sheet yet (the grid empties the cell editor when it is done)
export const isTyping = () => Boolean(document.getElementById('luckysheet-rich-text-editor')?.textContent)
  || document.activeElement?.id === 'luckysheet-functionbox-cell';

// Puts it into the sheet, as pressing Enter would
export const finishTyping = async () => {
  if (!isTyping()) return;
  const box = document.getElementById(document.activeElement?.id === 'luckysheet-functionbox-cell' ? 'luckysheet-functionbox-cell' : 'luckysheet-rich-text-editor');
  box?.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true, cancelable: true } as KeyboardEventInit));
  await new Promise((resolve) => setTimeout(resolve, 60));
};
