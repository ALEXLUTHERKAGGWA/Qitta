/** Preserve atom sizes/offsets while zeroing location and descriptive metadata. */
export function scrubMp4(bytes: Uint8Array) {
  const out = bytes.slice();
  const view = new DataView(out.buffer);
  const four = (p: number) => String.fromCharCode(...out.slice(p, p + 4));
  if (out.length < 16 || four(4) !== 'ftyp') throw Error('unsupportedMedia');
  const containers = new Set([
    'moov',
    'trak',
    'mdia',
    'minf',
    'stbl',
    'edts',
    'dinf',
    'mvex',
    'moof',
    'traf',
    'mfra',
  ]);
  const metadata = new Set(['udta', 'meta', 'uuid', 'ilst', 'loci', '©xyz']);
  let sawVideo = false;
  let sawMediaData = false;
  const walk = (start: number, end: number, depth: number) => {
    if (depth > 20) throw Error('unsupportedMedia');
    for (let p = start; p < end;) {
      if (p + 8 > end) throw Error('unsupportedMedia');
      let size = view.getUint32(p);
      let header = 8;
      const type = four(p + 4);
      if (size === 1) {
        if (p + 16 > end || view.getUint32(p + 8) !== 0) throw Error('unsupportedMedia');
        size = view.getUint32(p + 12);
        header = 16;
      }
      if (size === 0) size = end - p;
      if (size < header || p + size > end) throw Error('unsupportedMedia');
      if (type === 'mdat' && depth === 0 && size > header) sawMediaData = true;
      if (type === 'hdlr') {
        const handler = four(p + header + 8);
        if (size < header + 12 || !['vide', 'soun'].includes(handler))
          throw Error('unsupportedMedia');
        sawVideo ||= handler === 'vide';
      }
      if (['mvhd', 'tkhd', 'mdhd'].includes(type)) {
        const version = out[p + header];
        const dateBytes = version === 1 ? 16 : 8;
        if (version > 1 || size < header + 4 + dateBytes) throw Error('unsupportedMedia');
        out.fill(0, p + header + 4, p + header + 4 + dateBytes);
      }
      if (metadata.has(type)) {
        out.set([102, 114, 101, 101], p + 4);
        out.fill(0, p + header, p + size);
      } else if (containers.has(type)) walk(p + header, p + size, depth + 1);
      p += size;
    }
  };
  walk(0, out.length, 0);
  if (!sawVideo || !sawMediaData) throw Error('unsupportedMedia');
  return out;
}
