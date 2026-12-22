import { CSSProperties, DragEvent, ReactNode, RefObject, useEffect, useRef, useState } from 'react';
import s from '@/styles/sign.module.css';

// Draws each page of a PDF at the width of the screen and lets the builder lay things over it.

export type PageSize = { width: number; height: number };
export const SIGNER_COLOURS = ['#13805b', '#b4540a', '#2456b8', '#a3225f', '#6b4fb3', '#0e7a86', '#8a6d00', '#c8372f', '#4a463c', '#3c7a1f'];
export const colourOf = (n: number) => (n < 0 ? '#c8372f' : SIGNER_COLOURS[n % SIGNER_COLOURS.length]);

async function openPdf(bytes: Uint8Array) {
  const pdfjs = await import('pdfjs-dist');
  if (!pdfjs.GlobalWorkerOptions.workerSrc) {
    pdfjs.GlobalWorkerOptions.workerSrc = new URL('pdfjs-dist/build/pdf.worker.min.mjs', import.meta.url).toString();
  }
  // pdf.js takes over the buffer it is given, so it gets a copy
  return pdfjs.getDocument({ data: bytes.slice() }).promise;
}

function PageCanvas({ doc, number }: { doc: any; number: number }) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    let task: any = null;
    let live = true;
    doc.getPage(number).then((page: any) => {
      const canvas = ref.current;
      if (!live || !canvas) return;
      const viewport = page.getViewport({ scale: 1640 / page.getViewport({ scale: 1 }).width });
      canvas.width = viewport.width;
      canvas.height = viewport.height;
      task = page.render({ canvasContext: canvas.getContext('2d')!, viewport });
      task.promise.catch(() => undefined);
    });
    return () => { live = false; task?.cancel(); };
  }, [doc, number]);
  return <canvas ref={ref} aria-hidden="true" />;
}

export default function SignPages({ bytes, blanks, holder, onSizes, onDropKind, onRemoveBlank, onError, children }: {
  bytes: Uint8Array; blanks: number; holder: RefObject<HTMLDivElement | null>;
  onSizes: (sizes: PageSize[]) => void;
  onDropKind: (kind: string, x: number, y: number) => void;
  onRemoveBlank: () => void;
  onError: (message: string) => void;
  children: (page: number, size: PageSize) => ReactNode;
}) {
  const [doc, setDoc] = useState<any>(null);
  const [sizes, setSizes] = useState<PageSize[]>([]);
  const [over, setOver] = useState(0);

  useEffect(() => {
    let live = true;
    let opened: any = null;
    openPdf(bytes).then(async (pdf) => {
      opened = pdf;
      const list: PageSize[] = [];
      for (let n = 1; n <= pdf.numPages; n += 1) {
        const view = (await pdf.getPage(n)).getViewport({ scale: 1 });
        list.push({ width: view.width, height: view.height });
      }
      if (!live) return;
      setSizes(list);
      setDoc(pdf);
      onSizes(list);
    }).catch(() => { if (live) onError('This document could not be shown. Try saving it again as a PDF.'); });
    return () => { live = false; opened?.destroy(); };
  }, [bytes]);

  if (!doc) return <div className={s.pages} role="status"><p className="muted">Opening the document…</p></div>;
  const all = [...sizes, ...Array.from({ length: blanks }, () => sizes[sizes.length - 1])];
  const drop = (event: DragEvent) => {
    event.preventDefault();
    setOver(0);
    const kind = event.dataTransfer.getData('text/sign-field');
    if (kind) onDropKind(kind, event.clientX, event.clientY);
  };
  return (
    <div className={s.pages} ref={holder}>
      {all.map((size, i) => {
        const number = i + 1;
        const added = number > sizes.length;
        return (
          <div key={number} className={s.pageWrap}>
            <div className={s.pageLabel}>
              <span>Page {number} of {all.length}{added ? ' (added)' : ''}</span>
              {added && number === all.length && <button type="button" className="ghost small" onClick={onRemoveBlank}>Remove this page</button>}
            </div>
            <div className={`${s.page} ${over === number ? s.pageOver : ''}`} data-page={number} style={{ aspectRatio: `${size.width} / ${size.height}` } as CSSProperties}
              onDragOver={(e) => { e.preventDefault(); setOver(number); }} onDragLeave={() => setOver(0)} onDrop={drop}>
              {!added && <PageCanvas doc={doc} number={number} />}
              {children(number, size)}
            </div>
          </div>
        );
      })}
    </div>
  );
}
