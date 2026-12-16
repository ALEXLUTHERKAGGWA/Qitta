export async function encodeCanvas(canvas: HTMLCanvasElement): Promise<Blob> {
  const encode = (type: string) =>
    new Promise<Blob>((resolve, reject) =>
      canvas.toBlob((b) => (b ? resolve(b) : reject(Error('unsupportedImage'))), type, 0.82),
    );
  const webp = await encode('image/webp');
  if (webp.type === 'image/webp') return webp;
  // Unsupported canvas encoders silently return PNG. Re-encode instead of relabelling it.
  const ctx = canvas.getContext('2d');
  if (!ctx) throw Error('unsupportedImage');
  ctx.globalCompositeOperation = 'destination-over';
  ctx.fillStyle = '#fff';
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  ctx.globalCompositeOperation = 'source-over';
  const jpeg = await encode('image/jpeg');
  if (jpeg.type !== 'image/jpeg') throw Error('unsupportedImage');
  return jpeg;
}
export async function cleanImage(file: File): Promise<Blob> {
  if (
    !['image/jpeg', 'image/png', 'image/webp'].includes(file.type) ||
    file.size > 15 * 1024 * 1024
  )
    throw Error('unsupportedImage');
  let image: ImageBitmap;
  try {
    image = await createImageBitmap(file);
  } catch {
    throw Error('unsupportedImage');
  }
  try {
    const scale = Math.min(1, 1600 / Math.max(image.width, image.height));
    const canvas = document.createElement('canvas');
    canvas.width = Math.round(image.width * scale);
    canvas.height = Math.round(image.height * scale);
    const ctx = canvas.getContext('2d');
    if (!ctx) throw Error('unsupportedImage');
    ctx.drawImage(image, 0, 0, canvas.width, canvas.height);
    return await encodeCanvas(canvas);
  } finally {
    image.close();
  }
}
export const blobData = (b: Blob) =>
  new Promise<string>((resolve, reject) => {
    const r = new FileReader();
    r.onload = () => resolve(String(r.result));
    r.onerror = reject;
    r.readAsDataURL(b);
  });
