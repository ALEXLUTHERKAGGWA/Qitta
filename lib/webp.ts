/** Remove metadata chunks from a WebP container without decoding the image. */
export function scrubWebp(input: Uint8Array) {
  const read = (p: number) =>
    new DataView(input.buffer, input.byteOffset, input.byteLength).getUint32(p, true);
  const str = (p: number, n: number) => String.fromCharCode(...input.slice(p, p + n));
  if (input.length < 20 || str(0, 4) !== 'RIFF' || str(8, 4) !== 'WEBP') throw Error('photos');
  const chunks: Uint8Array[] = [];
  let size = 4;
  let image = false;
  for (let p = 12; p + 8 <= input.length;) {
    const tag = str(p, 4);
    const n = read(p + 4);
    const end = p + 8 + n + (n % 2);
    if (end > input.length) throw Error('photos');
    if (['VP8 ', 'VP8L', 'VP8X', 'ALPH', 'ANIM', 'ANMF'].includes(tag)) {
      const chunk = input.slice(p, end);
      if (tag === 'VP8X') chunk[8] &= ~(0x20 | 0x08 | 0x04);
      chunks.push(chunk);
      size += chunk.length;
      if (['VP8 ', 'VP8L', 'ANMF'].includes(tag)) image = true;
    }
    p = end;
  }
  if (!image) throw Error('photos');
  const output = new Uint8Array(size + 8);
  output.set([82, 73, 70, 70], 0);
  new DataView(output.buffer).setUint32(4, size, true);
  output.set([87, 69, 66, 80], 8);
  let cursor = 12;
  for (const c of chunks) {
    output.set(c, cursor);
    cursor += c.length;
  }
  return output;
}
