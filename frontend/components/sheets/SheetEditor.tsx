// The spreadsheet grid itself (FortuneSheet). Browser only: load it with next/dynamic and ssr: false.
// The package is patched before every build, see scripts/patch-fortune-sheet.mjs.
import { useCallback, useEffect, useMemo, useRef } from 'react';
import { getBaseCurrency } from '@/lib/api';
import { Workbook } from '@fortune-sheet/react';
import '@fortune-sheet/react/dist/index.css';
import { openContent, type SheetTab } from '@/lib/sheets';
import s from '@/styles/sheets.module.css';

// The full toolbar without the screenshot button (it can't include what the company's export rules would hide)
const TOOLS = ['undo', 'redo', 'format-painter', 'clear-format', '|', 'currency-format', 'percentage-format', 'number-decrease', 'number-increase', 'format', '|', 'font', '|', 'font-size', '|',
  'bold', 'italic', 'strike-through', 'underline', '|', 'font-color', 'background', 'border', 'merge-cell', '|', 'horizontal-align', 'vertical-align', 'text-wrap', 'text-rotation', '|',
  'freeze', 'conditionFormat', 'filter', 'link', 'comment', 'quick-formula', 'dataVerification', 'splitColumn', 'search'];

const currencySign = () => {
  const code = getBaseCurrency();
  try { return new Intl.NumberFormat('en', { style: 'currency', currency: code, currencyDisplay: 'narrowSymbol' }).formatToParts(0).find((p) => p.type === 'currency')?.value || code; } catch { return code; }
};

export default function SheetEditor({ content, editable, onChange, bare }: {
  content: unknown;               // read once: give the component a new key to load something else
  editable: boolean;
  // byPerson is false for what the grid does to itself on opening: that is not a change to save
  onChange?: (tabs: SheetTab[], byPerson: boolean) => void;
  bare?: boolean;                 // no toolbar or formula bar, for people who can only look
}) {
  const first = useRef(content);
  const touched = useRef(false);
  const listener = useRef(onChange);
  listener.current = onChange;
  // Always the same function: the grid reports a change every time it is handed a new one
  const changed = useCallback((tabs: unknown) => listener.current?.(tabs as SheetTab[], touched.current), []);
  // The grid only measures itself again when the window changes size, not when a notice above it takes some of its room
  const box = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!box.current) return;
    let height = box.current.clientHeight, width = box.current.clientWidth;
    const watch = new ResizeObserver(([entry]) => {
      const el = entry.target as HTMLElement;
      if (el.clientHeight === height && el.clientWidth === width) return;
      height = el.clientHeight; width = el.clientWidth;
      window.dispatchEvent(new Event('resize'));
    });
    watch.observe(box.current);
    return () => watch.disconnect();
  }, []);
  const touch = () => { touched.current = true; };
  const { data, error } = useMemo(() => { try { return { data: openContent(first.current), error: '' }; } catch (err: any) { return { data: null, error: err.message as string }; } }, []);
  if (!data) return <p className={s.message} role="alert">{error}</p>;
  return (
    // Keys typed here belong to the grid, not to the app's own shortcuts ("g i", "/", "?")
    <div ref={box} className={s.grid} data-gramm="false" onPointerDownCapture={touch} onKeyDownCapture={touch} onPasteCapture={touch} onKeyDown={(event) => { if (event.key !== 'Escape' || editable) event.stopPropagation(); }}>
      <Workbook
        data={data as any}
        allowEdit={editable}
        showToolbar={editable && !bare}
        showFormulaBar={!bare}
        toolbarItems={TOOLS}
        lang="en"
        currency={currencySign()}
        onChange={changed}
      />
    </div>
  );
}
