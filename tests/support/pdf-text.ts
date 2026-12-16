import { inflateSync } from 'node:zlib';
/** Decode the ToUnicode CMap used by the embedded Type0 font, rather than
 * assuming built-in Helvetica's literal ASCII representation. */
export function pdfText(pdf: string) {
  const streams: string[] = [];
  for (const match of pdf.matchAll(/<<([^]*?)>>\s*stream\r?\n([^]*?)\r?\nendstream/g)) {
    if (match[1].includes('/FlateDecode')) {
      try {
        streams.push(inflateSync(Buffer.from(match[2], 'latin1')).toString('latin1'));
      } catch {}
    }
  }
  pdf += '\n' + streams.join('\n');
  const glyphs = new Map<string, string>();
  for (const block of pdf.matchAll(/beginbfchar([\s\S]*?)endbfchar/g))
    for (const pair of block[1].matchAll(/<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>/g)) {
      let value = '';
      for (let i = 0; i < pair[2].length; i += 4)
        value += String.fromCharCode(parseInt(pair[2].slice(i, i + 4), 16));
      glyphs.set(pair[1].toLowerCase().padStart(4, '0'), value);
    }
  return [...pdf.matchAll(/<([0-9A-Fa-f]+)>\s*Tj/g)]
    .map(
      (m) =>
        m[1]
          .match(/.{4}/g)
          ?.map((g) => glyphs.get(g.toLowerCase()) || '')
          .join('') || '',
    )
    .join('\n');
}
