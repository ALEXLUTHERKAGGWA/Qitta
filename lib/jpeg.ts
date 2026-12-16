/** Remove JPEG APP/COM metadata, including EXIF/GPS, XMP and IPTC, without decoding pixels. */
export function scrubJpeg(input: Uint8Array): Uint8Array {
  if (input.length < 4 || input[0] !== 255 || input[1] !== 216) throw Error('photos');
  const chunks: Uint8Array[] = [input.slice(0, 2)];
  let p = 2;
  let sawScan = false;
  while (p < input.length) {
    const start = p;
    if (input[p++] !== 255) throw Error('photos');
    while (input[p] === 255) p++;
    const marker = input[p++];
    if (marker === undefined || marker === 0 || marker === 216) throw Error('photos');
    if (marker === 217) {
      if (!sawScan) throw Error('photos');
      chunks.push(new Uint8Array([255, 217]));
      const size = chunks.reduce((n, c) => n + c.length, 0);
      const out = new Uint8Array(size);
      let at = 0;
      for (const c of chunks) {
        out.set(c, at);
        at += c.length;
      }
      return out;
    }
    if (marker === 1 || (marker >= 208 && marker <= 215)) {
      chunks.push(input.slice(start, p));
      continue;
    }
    if (p + 2 > input.length) throw Error('photos');
    const length = (input[p] << 8) | input[p + 1];
    if (length < 2 || p + length > input.length) throw Error('photos');
    const end = p + length;
    if (!((marker >= 224 && marker <= 239) || marker === 254)) chunks.push(input.slice(start, end));
    p = end;
    if (marker === 218) {
      sawScan = true;
      const scanStart = p;
      while (p < input.length) {
        if (input[p] !== 255) {
          p++;
          continue;
        }
        let q = p + 1;
        while (input[q] === 255) q++;
        const code = input[q];
        if (code === 0 || (code >= 208 && code <= 215)) {
          p = q + 1;
          continue;
        }
        break;
      }
      chunks.push(input.slice(scanStart, p));
    }
  }
  throw Error('photos');
}
