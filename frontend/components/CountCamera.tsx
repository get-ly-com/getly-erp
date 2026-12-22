import { useEffect, useRef, useState } from 'react';
import { isNativeApp, takePhoto } from '@/lib/native';

// A camera that keeps scanning: every barcode it reads is handed back, and the same code is
// ignored for a moment so one item held in front of the camera counts once.
// Reads with the browser's own BarcodeDetector where there is one (Chrome on Android, desktop);
// elsewhere (iPhone Safari, Firefox) it loads the open-source ZXing reader once from jsDelivr.
// If the live camera can't start (some phone-app setups), "Take a photo" reads the code from a photo.

const FORMATS = ['ean_13', 'ean_8', 'upc_a', 'upc_e', 'code_128', 'code_39', 'code_93', 'itf', 'codabar', 'qr_code', 'data_matrix'];
const ZXING_URL = 'https://cdn.jsdelivr.net/npm/@zxing/library@0.21.3/umd/index.min.js';
const SAME_CODE_MS = 1500;

type Reader = (source: HTMLVideoElement | HTMLCanvasElement) => Promise<string | null>;

let zxingLoad: Promise<any> | null = null;
// Loads the fallback reader; call early (while there is signal) so it is ready later
export function preloadBarcodeReader(): Promise<any> {
  if (typeof window === 'undefined') return Promise.resolve(null);
  if ('BarcodeDetector' in window) return Promise.resolve(null);
  if ((window as any).ZXing) return Promise.resolve((window as any).ZXing);
  if (!zxingLoad) {
    zxingLoad = new Promise((resolve, reject) => {
      const script = document.createElement('script');
      script.src = ZXING_URL;
      script.async = true;
      script.crossOrigin = 'anonymous';
      script.onload = () => ((window as any).ZXing ? resolve((window as any).ZXing) : reject(new Error('no reader')));
      script.onerror = () => { zxingLoad = null; reject(new Error('The barcode reader could not be loaded')); };
      document.head.appendChild(script);
    });
  }
  return zxingLoad;
}

async function makeReader(): Promise<Reader> {
  const Detector = typeof window !== 'undefined' ? (window as any).BarcodeDetector : null;
  if (Detector) {
    const supported: string[] = Detector.getSupportedFormats ? await Detector.getSupportedFormats() : FORMATS;
    const formats = FORMATS.filter((f) => supported.includes(f));
    if (formats.length) {
      const detector = new Detector({ formats });
      return async (source) => {
        const found = await detector.detect(source);
        return found.find((row: any) => row.rawValue?.trim())?.rawValue.trim() || null;
      };
    }
  }
  const ZXing = await preloadBarcodeReader();
  if (!ZXing) throw new Error('No barcode reader');
  const reader = new ZXing.MultiFormatReader();
  const canvas = document.createElement('canvas');
  return async (source) => {
    let from: HTMLCanvasElement;
    if (source instanceof HTMLVideoElement) {
      const w = source.videoWidth;
      const h = source.videoHeight;
      if (!w || !h) return null;
      // Read the middle of the picture, where the aim box is; smaller is quicker
      const cw = Math.round(w * 0.8);
      const ch = Math.round(h * 0.5);
      canvas.width = cw;
      canvas.height = ch;
      canvas.getContext('2d')!.drawImage(source, (w - cw) / 2, (h - ch) / 2, cw, ch, 0, 0, cw, ch);
      from = canvas;
    } else {
      from = source;
    }
    try {
      const picture = new ZXing.BinaryBitmap(new ZXing.HybridBinarizer(new ZXing.HTMLCanvasElementLuminanceSource(from)));
      return reader.decode(picture).getText().trim() || null;
    } catch {
      return null;
    }
  };
}

async function readPhoto(file: File): Promise<string | null> {
  const read = await makeReader();
  const url = URL.createObjectURL(file);
  try {
    const img = new Image();
    await new Promise((resolve, reject) => { img.onload = resolve; img.onerror = reject; img.src = url; });
    const canvas = document.createElement('canvas');
    canvas.width = img.naturalWidth;
    canvas.height = img.naturalHeight;
    canvas.getContext('2d')!.drawImage(img, 0, 0);
    return await read(canvas);
  } finally {
    URL.revokeObjectURL(url);
  }
}

export default function CountCamera({ onCode, onClose, what = 'barcode' }: { onCode: (code: string) => void; onClose: () => void; what?: string }) {
  const video = useRef<HTMLVideoElement>(null);
  const [problem, setProblem] = useState('');
  const [ready, setReady] = useState(false);
  const [last, setLast] = useState('');
  const handler = useRef(onCode);
  handler.current = onCode;

  useEffect(() => {
    let stopped = false;
    let stream: MediaStream | null = null;
    let timer: number | undefined;
    let lastCode = '';
    let lastAt = 0;
    const stop = () => {
      stopped = true;
      if (timer) window.clearTimeout(timer);
      stream?.getTracks().forEach((t) => t.stop());
      stream = null;
    };
    (async () => {
      try {
        if (!navigator.mediaDevices?.getUserMedia) throw Object.assign(new Error('no camera api'), { name: 'NoApi' });
        const read = await makeReader();
        stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: 'environment', width: { ideal: 1280 }, height: { ideal: 720 } }, audio: false });
        if (stopped || !video.current) return stop();
        video.current.srcObject = stream;
        await video.current.play();
        setReady(true);
        const look = async () => {
          if (stopped || !video.current) return;
          try {
            if (video.current.readyState >= 2) {
              const code = await read(video.current);
              const now = Date.now();
              if (code && !stopped && (code !== lastCode || now - lastAt > SAME_CODE_MS)) {
                lastCode = code;
                lastAt = now;
                setLast(code);
                try { navigator.vibrate?.(60); } catch { /* no vibration */ }
                handler.current(code);
              } else if (code) {
                lastAt = now;
              }
            }
          } catch {
            // A frame that can't be read is skipped
          }
          timer = window.setTimeout(look, 150);
        };
        look();
      } catch (err: any) {
        if (stopped) return;
        const name = err?.name;
        if (name === 'NotAllowedError' || name === 'SecurityError') setProblem('ErpJoy isn’t allowed to use the camera. Allow camera access in your settings, or take a photo of the barcode, or type the code.');
        else if (name === 'NotFoundError' || name === 'OverconstrainedError') setProblem('No camera was found. Type the code instead.');
        else if (name === 'NotReadableError') setProblem('Another app is using the camera. Close it and try again.');
        else if (/reader/i.test(err?.message || '')) setProblem('The barcode reader needs signal the first time. Type the code or search for the item instead.');
        else setProblem('The live camera couldn’t start here. Take a photo of the barcode, or type the code.');
      }
    })();
    return stop;
  }, []);

  const photo = async () => {
    try {
      const file = await takePhoto('camera');
      if (!file) return;
      const code = await readPhoto(file);
      if (code) { setLast(code); handler.current(code); } else setProblem('No barcode found in that photo. Try again closer, with the code flat and in focus.');
    } catch (err: any) {
      setProblem(err.message || 'The photo couldn’t be read.');
    }
  };

  return (
    <div className="count-camera" role="dialog" aria-label={`${what} camera`}>
      {problem ? <p className="error" role="alert" style={{ margin: 0 }}>{what === 'barcode' ? problem : `The ${what} couldn’t be read here. Allow ErpJoy to use the camera in your settings, or point your phone’s own camera app at it.`}</p> : (
        <div className="scanner-view" style={{ maxHeight: '38vh' }}>
          <video ref={video} muted playsInline aria-label="Camera view" />
          <div className="scanner-aim" aria-hidden="true" />
        </div>
      )}
      <p className="muted small" role="status" aria-live="polite" style={{ margin: '6px 0' }}>
        {problem ? '' : ready ? (what !== 'barcode' ? `Point at the ${what}. It is read as soon as it is clear.` : last ? `Read ${last}. Keep scanning.` : 'Point at a barcode. Each one is added as it is read.') : 'Starting the camera…'}
      </p>
      <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
        {(problem || isNativeApp()) && <button type="button" className="always" onClick={photo} style={{ minHeight: 44 }}>Take a photo of the {what}</button>}
        <button type="button" className="always" onClick={onClose} style={{ minHeight: 44 }}>Close camera</button>
      </div>
    </div>
  );
}
