import { scrubJpeg } from './jpeg.ts';
import { scrubWebp } from './webp.ts';
export function scrubImage(bytes: Uint8Array, type: string) {
  if (type === 'image/jpeg') return scrubJpeg(bytes);
  if (type === 'image/webp') return scrubWebp(bytes);
  throw Error('photos');
}
export function imageExtension(type: string) {
  if (type === 'image/jpeg') return 'jpg';
  if (type === 'image/webp') return 'webp';
  throw Error('photos');
}
