// Phone photos are often 4 to 12 MB. A product photo is made smaller before it is sent, so lists stay quick to open.
const MAX_SIDE = 1400;
const SMALL_ENOUGH = 300 * 1024;
// WebP is left out: it can be animated, and is small already
const TYPES = ['image/jpeg', 'image/png'];

export const fitWithin = (width: number, height: number, max = MAX_SIDE) => {
  const scale = Math.min(1, max / Math.max(width, height, 1));
  return { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) };
};

// Gives back the original when it is already small, can't be read here, or wouldn't get smaller
export const shrinkImage = async (file: File): Promise<File> => {
  if (!TYPES.includes(file.type) || file.size <= SMALL_ENOUGH || typeof createImageBitmap !== 'function') return file;
  try {
    const bitmap = await createImageBitmap(file);
    const { width, height } = fitWithin(bitmap.width, bitmap.height);
    const canvas = document.createElement('canvas');
    canvas.width = width;
    canvas.height = height;
    const draw = canvas.getContext('2d');
    if (!draw) return file;
    draw.drawImage(bitmap, 0, 0, width, height);
    bitmap.close();
    // JPEG has no see-through background, so PNG goes to WebP
    const wanted = file.type === 'image/jpeg' ? 'image/jpeg' : 'image/webp';
    const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, wanted, 0.82));
    if (!blob || blob.size >= file.size) return file;
    // A browser that can't write WebP gives a PNG instead, so the name follows what came out
    const ext = blob.type === 'image/jpeg' ? 'jpg' : blob.type === 'image/webp' ? 'webp' : 'png';
    return new File([blob], `${file.name.replace(/\.[^.]*$/, '')}.${ext}`, { type: blob.type });
  } catch {
    return file;
  }
};
